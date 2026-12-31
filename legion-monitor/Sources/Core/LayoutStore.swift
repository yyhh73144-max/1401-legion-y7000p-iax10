import Foundation

/// 显式 UTF-8 JSON 持久化仪表盘布局配置；文件损坏或版本异常时安全回退默认布局并记录诊断日志。
final class LayoutStore: Sendable {
    let fileURL: URL

    static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LegionMonitor/layout.json")
    }

    init(fileURL: URL = LayoutStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    func load() -> AppLayoutConfig {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .makeDefault()
        }
        do {
            let raw = try String(contentsOf: fileURL, encoding: .utf8)
            guard let data = raw.data(using: .utf8) else {
                NSLog("LegionMonitor.LayoutStore: UTF-8 编码转换失败，回退默认布局")
                return .makeDefault()
            }
            let decoded = try JSONDecoder().decode(AppLayoutConfig.self, from: data)
            return normalize(decoded)
        } catch {
            NSLog("LegionMonitor.LayoutStore: 读取布局失败 (%@)，回退默认布局", error.localizedDescription)
            return .makeDefault()
        }
    }

    func save(_ config: AppLayoutConfig) throws {
        let normalized = normalize(config)
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalized)
        guard let utf8 = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        guard let outData = utf8.data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try outData.write(to: fileURL, options: .atomic)
    }

    private func normalize(_ config: AppLayoutConfig) -> AppLayoutConfig {
        var result = config
        result.version = AppLayoutConfig.currentVersion
        result.refreshIntervalSeconds = min(max(config.refreshIntervalSeconds, 0.5), 5.0)
        result.sidebarWidth = min(
            max(config.sidebarWidth, AppLayoutConfig.sidebarWidthRange.lowerBound),
            AppLayoutConfig.sidebarWidthRange.upperBound
        )

        var seenTabs = Set<BuiltinPage>()
        var orderedTabs = config.builtinTabOrder.filter { seenTabs.insert($0).inserted }
        for page in BuiltinPage.allCases where seenTabs.insert(page).inserted {
            orderedTabs.append(page)
        }
        result.builtinTabOrder = orderedTabs

        let hiddenSet = Set(config.hiddenBuiltinTabs)
        result.hiddenBuiltinTabs = orderedTabs.filter { hiddenSet.contains($0) }
        // 至少保留一个内置页面可见，避免用户误隐藏全部入口导致无法导航。
        if result.hiddenBuiltinTabs.count >= BuiltinPage.allCases.count {
            result.hiddenBuiltinTabs.removeAll { $0 == .overview }
        }
        if result.overviewCards.isEmpty {
            result.overviewCards = AppLayoutConfig.makeDefault().overviewCards
        }
        result.menuBarItemConfigs = MenuBarItemConfig.normalized(result.menuBarItemConfigs)
        let enabledKinds = result.menuBarItemConfigs.filter(\.enabled).map(\.kind)
        result.menuBarItems = enabledKinds.isEmpty ? [.battery] : enabledKinds
        return result
    }
}
