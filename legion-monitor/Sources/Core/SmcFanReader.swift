import Foundation
import IOKit

/// 通过 AppleSMC 只读读取标准风扇键（FNum / F<n>Ac），无风扇键时返回空数组。
final class SmcFanReader: @unchecked Sendable {
    private static let kernelIndexSMC: UInt32 = 2
    private static let cmdReadBytes: UInt8 = 5
    private static let cmdReadKeyInfo: UInt8 = 9

    private struct Vers {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct PLimit {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    private struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        // 对齐 AppleSMC C ABI（sizeof(SMCKeyData_keyInfo_t) == 12），避免 Swift 紧凑布局把结构压成 76 字节。
        var _pad0: UInt8 = 0
        var _pad1: UInt8 = 0
        var _pad2: UInt8 = 0
    }

    private struct SMCParam {
        var key: UInt32 = 0
        var vers = Vers()
        var _versPad: UInt16 = 0
        var pLimitData = PLimit()
        var keyInfo = KeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var _pad: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
    }

    static func verifyAbiLayout() -> Bool {
        MemoryLayout<SMCParam>.size == 80
            && MemoryLayout<SMCParam>.stride == 80
            && MemoryLayout<SMCParam>.offset(of: \.pLimitData) == 12
            && MemoryLayout<SMCParam>.offset(of: \.keyInfo) == 28
            && MemoryLayout<SMCParam>.offset(of: \.result) == 40
            && MemoryLayout<SMCParam>.offset(of: \.data8) == 42
            && MemoryLayout<SMCParam>.offset(of: \.data32) == 44
            && MemoryLayout<SMCParam>.offset(of: \.bytes) == 48
    }

    private let lock = NSLock()
    private var conn: io_connect_t = 0
    private var openAttempted = false
    private var fanKeysUnsupported = false

    deinit {
        lock.lock()
        if conn != 0 {
            IOServiceClose(conn)
            conn = 0
        }
        lock.unlock()
    }

    func readFanRpms() -> [Int] {
        lock.lock()
        defer { lock.unlock() }

        if !openAttempted {
            openAttempted = true
            let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
            if svc != 0 {
                var c: io_connect_t = 0
                if IOServiceOpen(svc, mach_task_self_, 0, &c) == KERN_SUCCESS {
                    conn = c
                }
                IOObjectRelease(svc)
            }
        }
        if fanKeysUnsupported {
            return []
        }
        guard conn != 0,
              let count = readNumber("FNum"),
              count > 0 else {
            // 无 FNum 或风扇数为 0 时缓存状态，避免每秒反复调用 AppleSMC 产生无意义开销或日志。
            fanKeysUnsupported = true
            return []
        }

        let maxFans = min(Int(count), 8)
        var rpms: [Int] = []
        rpms.reserveCapacity(maxFans)
        for i in 0..<maxFans {
            if let rpm = readNumber("F\(i)Ac"), rpm >= 0 && rpm < 20_000 {
                rpms.append(Int(rpm.rounded()))
            }
        }
        return rpms
    }

    private func readNumber(_ keyName: String) -> Double? {
        guard let key = fourCC(keyName) else { return nil }
        var infoIn = SMCParam()
        infoIn.key = key
        infoIn.data8 = Self.cmdReadKeyInfo
        guard let infoOut = call(infoIn), infoOut.keyInfo.dataSize > 0, infoOut.keyInfo.dataSize <= 32 else {
            return nil
        }

        var readIn = SMCParam()
        readIn.key = key
        readIn.keyInfo.dataSize = infoOut.keyInfo.dataSize
        readIn.data8 = Self.cmdReadBytes
        guard let readOut = call(readIn) else {
            return nil
        }

        let size = Int(infoOut.keyInfo.dataSize)
        let typeCode = infoOut.keyInfo.dataType
        let raw = withUnsafeBytes(of: readOut.bytes) { Array($0.prefix(size)) }

        let fltType = fourCC("flt ")
        let fpe2Type = fourCC("fpe2")
        let ui8Type = fourCC("ui8 ")
        let ui16Type = fourCC("ui16")

        if typeCode == fltType, raw.count == 4 {
            let val = raw.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
            return val.isFinite ? Double(val) : nil
        }
        if typeCode == fpe2Type, raw.count == 2 {
            let val = (UInt16(raw[0]) << 8) | UInt16(raw[1])
            return Double(val) / 4.0
        }
        if typeCode == ui8Type, let first = raw.first {
            return Double(first)
        }
        if typeCode == ui16Type, raw.count == 2 {
            let val = (UInt16(raw[0]) << 8) | UInt16(raw[1])
            return Double(val)
        }
        return nil
    }

    private func call(_ input: SMCParam) -> SMCParam? {
        var inp = input
        var out = SMCParam()
        var outSize = MemoryLayout<SMCParam>.stride
        let kr = IOConnectCallStructMethod(
            conn,
            Self.kernelIndexSMC,
            &inp,
            MemoryLayout<SMCParam>.stride,
            &out,
            &outSize
        )
        guard kr == KERN_SUCCESS, out.result == 0 else {
            return nil
        }
        return out
    }

    private func fourCC(_ s: String) -> UInt32? {
        let bytes = Array(s.utf8)
        guard bytes.count == 4 else { return nil }
        return (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
    }
}
