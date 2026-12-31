import AppKit
import Foundation

/// 进程图标轻量内存缓存：优先复用运行中应用图标或 `.app` 包图标，避免每拍访问磁盘。
@MainActor
final class ProcessIconCache {
    static let shared = ProcessIconCache()

    private let cache = NSCache<NSString, NSImage>()
    private var missingKeys = Set<String>()

    private init() {
        cache.countLimit = 256
    }

    func icon(for pid: Int32, executablePath: String, appBundlePath: String?, category: ProcessCategory) -> NSImage? {
        let lookupKey: String
        if let appBundlePath, !appBundlePath.isEmpty {
            lookupKey = "bundle:\(appBundlePath)"
        } else if !executablePath.isEmpty {
            lookupKey = "path:\(executablePath)"
        } else {
            return nil
        }

        if let cached = cache.object(forKey: lookupKey as NSString) {
            return cached
        }
        if missingKeys.contains(lookupKey) {
            return nil
        }

        var resolved: NSImage?
        if let app = NSRunningApplication(processIdentifier: pid), let appIcon = app.icon {
            resolved = appIcon
        } else if let appBundlePath, !appBundlePath.isEmpty, FileManager.default.fileExists(atPath: appBundlePath) {
            resolved = NSWorkspace.shared.icon(forFile: appBundlePath)
        } else if !executablePath.isEmpty, category == .app, FileManager.default.fileExists(atPath: executablePath) {
            resolved = NSWorkspace.shared.icon(forFile: executablePath)
        } else if !executablePath.isEmpty,
                  let bundleRoot = Self.extractAppBundleRoot(from: executablePath),
                  FileManager.default.fileExists(atPath: bundleRoot) {
            resolved = NSWorkspace.shared.icon(forFile: bundleRoot)
        }

        guard let resolved else {
            // 仅对明确非 App 命令行/守护进程记缺失，避免频繁查盘。
            if missingKeys.count > 512 { missingKeys.removeAll() }
            missingKeys.insert(lookupKey)
            return nil
        }

        let sized = Self.resize(resolved, to: NSSize(width: 32, height: 32))
        cache.setObject(sized, forKey: lookupKey as NSString)
        return sized
    }

    nonisolated static func extractAppBundleRoot(from path: String) -> String? {
        guard let range = path.range(of: ".app/") else {
            return path.hasSuffix(".app") ? path : nil
        }
        return String(path[..<range.upperBound].dropLast())
    }

    private static func resize(_ source: NSImage, to size: NSSize) -> NSImage {
        let copy = NSImage(size: size)
        copy.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1.0)
        copy.unlockFocus()
        copy.isTemplate = false
        return copy
    }
}
