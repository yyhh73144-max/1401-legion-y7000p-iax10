import Foundation

final class ServiceMetaStore: Sendable {
    private struct Payload: Codable {
        var pinnedLabels: [String]
        var notes: [String: String]
    }

    let fileURL: URL

    static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LegionMonitor/service_meta.json")
    }

    init(fileURL: URL = ServiceMetaStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    func load() -> (pinnedLabels: Set<String>, notes: [String: String]) {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return ([], [:])
        }
        do {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            guard let data = text.data(using: .utf8) else { return ([], [:]) }
            let payload = try JSONDecoder().decode(Payload.self, from: data)
            return (Set(payload.pinnedLabels), payload.notes)
        } catch {
            NSLog("LegionMonitor.ServiceMetaStore: 读取服务元数据失败 (%@)", error.localizedDescription)
            return ([], [:])
        }
    }

    func save(pinnedLabels: Set<String>, notes: [String: String]) throws {
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let payload = Payload(pinnedLabels: pinnedLabels.sorted(), notes: notes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        guard let utf8 = String(data: data, encoding: .utf8)?.data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try utf8.write(to: fileURL, options: .atomic)
    }
}
