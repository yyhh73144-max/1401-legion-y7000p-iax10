import Foundation
import SQLite3

/// SQLite3 WAL 持久化存储，保留最近 30 天遥测记录并按查询窗口做 SQL 分桶聚合。
/// 保持纯 Foundation + SQLite3（不引入 AppKit/SwiftUI），便于单元测试直接链接验证。
final class HistoryStore: @unchecked Sendable {
    private static let retentionSeconds: Int64 = 30 * 24 * 60 * 60
    private static let pruneEveryWrites = 60
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private let lock = NSLock()
    private let databaseURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var db: OpaquePointer?
    private var writeCounter = 0

    static var defaultDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LegionMonitor/history.sqlite")
    }

    init(databaseURL: URL = HistoryStore.defaultDatabaseURL) {
        self.databaseURL = databaseURL
        openAndPrepare()
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        lock.unlock()
    }

    func append(sample: TelemetrySample, topProcesses: [SpikeProcess]) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = """
        INSERT OR REPLACE INTO telemetry_history (
            ts, cpu, mem, disk_r, disk_w, net_d, net_u,
            cpu_w, cpu_t, bat_pct, bat_w, gpu_vram, gpu_w, igpu_w, gpu_t, gpu_u, top_processes
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            logSQLiteError(db, stage: "prepare append")
            return
        }
        defer { sqlite3_finalize(stmt) }

        let ts = Int64(sample.timestamp.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 1, ts)
        sqlite3_bind_double(stmt, 2, sample.cpu.totalUsage)
        sqlite3_bind_double(stmt, 3, sample.memory.usedPercent)
        sqlite3_bind_double(stmt, 4, sample.disk.readBytesPerSec)
        sqlite3_bind_double(stmt, 5, sample.disk.writeBytesPerSec)
        sqlite3_bind_double(stmt, 6, sample.network.downloadBytesPerSec)
        sqlite3_bind_double(stmt, 7, sample.network.uploadBytesPerSec)
        bindOptionalDouble(stmt, index: 8, value: sample.power.effectiveCpuWatts)
        bindOptionalDouble(stmt, index: 9, value: sample.power.effectiveCpuTempC)
        if let batPct = sample.battery?.percentage {
            sqlite3_bind_int64(stmt, 10, Int64(batPct))
        } else {
            sqlite3_bind_null(stmt, 10)
        }
        bindOptionalDouble(stmt, index: 11, value: sample.battery?.watts)
        sqlite3_bind_int64(stmt, 12, sample.gpu.vramAllocatedBytes)
        bindOptionalDouble(stmt, index: 13, value: sample.gpu.powerWatts)
        bindOptionalDouble(stmt, index: 14, value: sample.gpu.hybrid?.igpuPowerWatts ?? sample.power.igpuPowerWatts)
        bindOptionalDouble(stmt, index: 15, value: sample.gpu.temperatureC)
        bindOptionalDouble(stmt, index: 16, value: sample.gpu.utilizationPercent)

        let jsonString: String
        if let data = try? encoder.encode(topProcesses) {
            jsonString = String(decoding: data, as: UTF8.self)
        } else {
            jsonString = "[]"
        }
        sqlite3_bind_text(stmt, 17, jsonString, -1, Self.sqliteTransient)

        if sqlite3_step(stmt) != SQLITE_DONE {
            logSQLiteError(db, stage: "step append")
            return
        }

        writeCounter += 1
        if writeCounter >= Self.pruneEveryWrites {
            writeCounter = 0
            pruneExpiredLocked(db: db, nowTs: ts)
        }
    }

    func query(range: HistoryRange) -> [HistoryPoint] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let nowTs = Int64(Date().timeIntervalSince1970)
        let cutoff = nowTs - Int64(range.durationSeconds)
        let bucket = Int64(max(1, range.bucketSeconds))

        // 按时间桶聚合均值，并取桶内 CPU 峰值对应的 top_processes 供尖峰排查。
        let sql = """
        WITH bucketed AS (
            SELECT
                (ts / ?) AS bucket_id,
                ts, cpu, mem, disk_r, disk_w, net_d, net_u,
                cpu_w, cpu_t, bat_pct, bat_w, gpu_vram, gpu_w, igpu_w, gpu_t, gpu_u, top_processes,
                ROW_NUMBER() OVER (PARTITION BY (ts / ?) ORDER BY cpu DESC, ts DESC) AS rn
            FROM telemetry_history
            WHERE ts >= ?
        )
        SELECT
            MAX(ts),
            AVG(cpu),
            AVG(mem),
            AVG(disk_r),
            AVG(disk_w),
            AVG(net_d),
            AVG(net_u),
            AVG(cpu_w),
            AVG(cpu_t),
            AVG(bat_pct),
            AVG(bat_w),
            AVG(gpu_vram),
            AVG(gpu_w),
            AVG(igpu_w),
            AVG(gpu_t),
            AVG(gpu_u),
            MAX(CASE WHEN rn = 1 THEN top_processes END)
        FROM bucketed
        GROUP BY bucket_id
        ORDER BY bucket_id ASC;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            logSQLiteError(db, stage: "prepare query")
            return []
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, bucket)
        sqlite3_bind_int64(stmt, 2, bucket)
        sqlite3_bind_int64(stmt, 3, cutoff)

        var points: [HistoryPoint] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let ts = sqlite3_column_int64(stmt, 0)
            let batPct: Int? = sqlite3_column_type(stmt, 9) == SQLITE_NULL
                ? nil
                : Int(sqlite3_column_double(stmt, 9).rounded())

            var spikes: [SpikeProcess] = []
            if sqlite3_column_type(stmt, 16) != SQLITE_NULL,
               let cText = sqlite3_column_text(stmt, 16) {
                let rawJson = String(cString: cText)
                if let data = rawJson.data(using: .utf8),
                   let decoded = try? decoder.decode([SpikeProcess].self, from: data) {
                    spikes = decoded
                }
            }

            points.append(
                HistoryPoint(
                    timestamp: Date(timeIntervalSince1970: TimeInterval(ts)),
                    cpuPercent: sqlite3_column_double(stmt, 1),
                    memoryPercent: sqlite3_column_double(stmt, 2),
                    diskReadBps: sqlite3_column_double(stmt, 3),
                    diskWriteBps: sqlite3_column_double(stmt, 4),
                    netDownBps: sqlite3_column_double(stmt, 5),
                    netUpBps: sqlite3_column_double(stmt, 6),
                    cpuWatts: optionalDouble(stmt, column: 7),
                    cpuTempC: optionalDouble(stmt, column: 8),
                    batteryPercent: batPct,
                    batteryWatts: optionalDouble(stmt, column: 10),
                    gpuVramBytes: Int64(sqlite3_column_double(stmt, 11).rounded()),
                    gpuWatts: optionalDouble(stmt, column: 12),
                    igpuWatts: optionalDouble(stmt, column: 13),
                    gpuTempC: optionalDouble(stmt, column: 14),
                    gpuUtilPercent: optionalDouble(stmt, column: 15),
                    topProcesses: spikes
                )
            )
        }
        return points
    }

    func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        execLocked(db: db, sql: "DELETE FROM telemetry_history; VACUUM;")
    }

    private func openAndPrepare() {
        lock.lock()
        defer { lock.unlock() }

        let parent = databaseURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        } catch {
            NSLog("LegionMonitor.HistoryStore: 创建数据目录失败: %@", error.localizedDescription)
            return
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle {
                logSQLiteError(handle, stage: "open")
                sqlite3_close(handle)
            }
            return
        }
        self.db = handle

        let initSQL = """
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        PRAGMA busy_timeout=3000;
        CREATE TABLE IF NOT EXISTS telemetry_history (
            ts INTEGER PRIMARY KEY,
            cpu REAL NOT NULL,
            mem REAL NOT NULL,
            disk_r REAL NOT NULL,
            disk_w REAL NOT NULL,
            net_d REAL NOT NULL,
            net_u REAL NOT NULL,
            cpu_w REAL,
            cpu_t REAL,
            bat_pct INTEGER,
            bat_w REAL,
            gpu_vram INTEGER NOT NULL,
            gpu_w REAL,
            igpu_w REAL,
            gpu_t REAL,
            gpu_u REAL,
            top_processes TEXT NOT NULL
        );
        """
        execLocked(db: handle, sql: initSQL)
        migrateSchemaLocked(db: handle)
        pruneExpiredLocked(db: handle, nowTs: Int64(Date().timeIntervalSince1970))
    }

    private func migrateSchemaLocked(db: OpaquePointer) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(telemetry_history);", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            return
        }
        defer { sqlite3_finalize(stmt) }
        var existing = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cName = sqlite3_column_text(stmt, 1) {
                existing.insert(String(cString: cName))
            }
        }
        if !existing.contains("gpu_t") {
            execLocked(db: db, sql: "ALTER TABLE telemetry_history ADD COLUMN gpu_t REAL;")
        }
        if !existing.contains("gpu_u") {
            execLocked(db: db, sql: "ALTER TABLE telemetry_history ADD COLUMN gpu_u REAL;")
        }
        if !existing.contains("igpu_w") {
            execLocked(db: db, sql: "ALTER TABLE telemetry_history ADD COLUMN igpu_w REAL;")
        }
    }

    private func pruneExpiredLocked(db: OpaquePointer, nowTs: Int64) {
        let cutoff = nowTs - Self.retentionSeconds
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM telemetry_history WHERE ts < ?;", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            return
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, cutoff)
        if sqlite3_step(stmt) != SQLITE_DONE {
            logSQLiteError(db, stage: "prune")
        }
    }

    private func execLocked(db: OpaquePointer, sql: String) {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            NSLog("LegionMonitor.HistoryStore: SQL 执行失败: %@", msg)
            sqlite3_free(errMsg)
        }
    }

    private func bindOptionalDouble(_ stmt: OpaquePointer, index: Int32, value: Double?) {
        if let value, value.isFinite {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func optionalDouble(_ stmt: OpaquePointer, column: Int32) -> Double? {
        sqlite3_column_type(stmt, column) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, column)
    }

    private func logSQLiteError(_ db: OpaquePointer, stage: String) {
        let msg = String(cString: sqlite3_errmsg(db))
        NSLog("LegionMonitor.HistoryStore [%@]: %@", stage, msg)
    }
}
