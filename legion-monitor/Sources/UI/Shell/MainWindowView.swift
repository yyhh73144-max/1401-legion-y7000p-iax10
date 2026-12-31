import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    @ObservedObject var monitor: MonitorStore
    @ObservedObject var charge: ChargeViewModel
    @ObservedObject var layout: LayoutViewModel
    @ObservedObject var processVM: ProcessViewModel
    @ObservedObject var connectionVM: ConnectionViewModel
    @ObservedObject var serviceVM: ServiceViewModel
    @ObservedObject var historyVM: HistoryViewModel

    @Namespace private var navNamespace
    @State private var showCreateGroupSheet = false
    @State private var editingGroup: CustomTabGroup?
    @State private var showLayoutSettings = false
    @State private var draggingBuiltinTab: BuiltinPage?
    @State private var draggingCustomTab: UUID?

    private static let refreshChoices: [Double] = [0.5, 1.0, 2.0, 5.0]

    private var preferredScheme: ColorScheme? {
        switch layout.config.theme {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }

    private var currentTitle: String {
        switch layout.selectedDestination {
        case .builtin(let page):
            return page.title
        case .custom(let id):
            return layout.config.customTabs.first(where: { $0.id == id })?.name ?? "自定义分组"
        }
    }

    private var currentSymbol: String {
        switch layout.selectedDestination {
        case .builtin(let page):
            return page.symbolName
        case .custom(let id):
            return layout.config.customTabs.first(where: { $0.id == id })?.symbolName ?? "rectangle.grid.2x2"
        }
    }

    var body: some View {
        Group {
            if layout.config.navigationMode == .sidebar {
                HStack(spacing: 0) {
                    sidebarPanel
                    ResizableDividerView(
                        currentWidth: layout.config.sidebarWidth,
                        range: AppLayoutConfig.sidebarWidthRange,
                        defaultWidth: AppLayoutConfig.defaultSidebarWidth
                    ) { width, animated in
                        layout.setSidebarWidth(width, animated: animated)
                    }
                    detailColumn(showsTopTrafficLightInset: false)
                }
            } else {
                VStack(spacing: 0) {
                    topTabBar
                    Divider()
                        .overlay(MonitorTheme.Colors.hairline)
                    detailColumn(showsTopTrafficLightInset: false)
                }
            }
        }
        .background(MonitorTheme.Colors.windowBackground)
        .overlay(alignment: .top) {
            if let error = monitor.lastError {
                ToastBannerView(message: error, isError: true) {
                    monitor.clearError()
                }
                .padding(.top, 52)
            } else if let toast = monitor.statusToast {
                ToastBannerView(message: toast) {
                    monitor.dismissToast()
                }
                .padding(.top, 52)
            }
        }
        .animation(MonitorTheme.Motion.snappy, value: monitor.lastError)
        .animation(MonitorTheme.Motion.snappy, value: monitor.statusToast)
        .preferredColorScheme(preferredScheme)
        .animation(MonitorTheme.Motion.standard, value: layout.config.navigationMode)
        .onChange(of: layout.selectedDestination) { _, destination in
            triggerInitialLoadIfNeeded(for: destination)
        }
        .sheet(isPresented: $showCreateGroupSheet) {
            CustomTabGroupSheet(
                title: "新建自定义分组",
                confirmLabel: "创建",
                name: "",
                symbolName: "rectangle.grid.2x2",
                onConfirm: { name, symbol in
                    withAnimation(MonitorTheme.Motion.standard) {
                        _ = layout.createCustomTab(name: name, symbolName: symbol)
                    }
                    showCreateGroupSheet = false
                },
                onCancel: {
                    showCreateGroupSheet = false
                }
            )
        }
        .sheet(item: $editingGroup) { group in
            CustomTabGroupSheet(
                title: "编辑自定义分组",
                confirmLabel: "保存",
                name: group.name,
                symbolName: group.symbolName,
                onConfirm: { name, symbol in
                    withAnimation(MonitorTheme.Motion.standard) {
                        layout.renameCustomTab(id: group.id, name: name, symbolName: symbol)
                    }
                    editingGroup = nil
                },
                onCancel: {
                    editingGroup = nil
                }
            )
        }
    }

    private var sidebarPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 为 macOS 透明标题栏红绿灯预留顶部空间。
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg.rectangle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(MonitorTheme.Colors.cpu)
                VStack(alignment: .leading, spacing: 0) {
                    Text("LegionMonitor")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("系统与电源监控")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 38)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    sectionHeader("监控视图")
                    ForEach(layout.visibleBuiltinTabs) { page in
                        sidebarBuiltinButton(page)
                    }

                    HStack {
                        sectionHeader("自定义分组")
                        Spacer()
                        Button {
                            showCreateGroupSheet = true
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("新建自定义分组")
                        .padding(.trailing, 8)
                    }
                    .padding(.top, 10)

                    if layout.config.customTabs.isEmpty {
                        Button {
                            showCreateGroupSheet = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .medium))
                                Text("创建分组视图")
                                    .font(.system(size: 11.5))
                            }
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(MonitorTheme.Colors.hairline, style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 4)
                    } else {
                        ForEach(layout.config.customTabs) { group in
                            sidebarCustomButton(group)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }

            Divider()
                .overlay(MonitorTheme.Colors.hairline)

            sidebarFooterSummary
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
        }
        .frame(width: CGFloat(layout.config.sidebarWidth))
        .background(.ultraThinMaterial)
    }

    private func sidebarBuiltinButton(_ page: BuiltinPage) -> some View {
        let dest = TabDestination.builtin(page)
        let isSelected = layout.selectedDestination == dest
        let canHide = layout.visibleBuiltinTabs.count > 1

        return Button {
            selectDestination(dest)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: page.symbolName)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(isSelected ? Color.white : MonitorTheme.Colors.cpu.opacity(0.88))
                Text(page.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.86))
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(MonitorTheme.Colors.cpu)
                        .matchedGeometryEffect(id: "activeNavPill", in: navNamespace)
                        .shadow(color: MonitorTheme.Colors.cpu.opacity(0.24), radius: 5, y: 2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(draggingBuiltinTab == page ? 0.5 : 1.0)
        .onDrag {
            draggingBuiltinTab = page
            return NSItemProvider(object: "builtin:\(page.rawValue)" as NSString)
        }
        .onDrop(
            of: [.text],
            delegate: BuiltinTabDropDelegate(target: page, dragging: $draggingBuiltinTab) { from, to in
                layout.moveBuiltinTab(dragging: from, to: to)
            }
        )
        .contextMenu {
            Button("隐藏「\(page.title)」") {
                withAnimation(MonitorTheme.Motion.standard) {
                    layout.toggleTabVisibility(page)
                }
            }
            .disabled(!canHide)
        }
    }

    private func sidebarCustomButton(_ group: CustomTabGroup) -> some View {
        let dest = TabDestination.custom(group.id)
        let isSelected = layout.selectedDestination == dest

        return Button {
            selectDestination(dest)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: group.symbolName)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(isSelected ? Color.white : MonitorTheme.Colors.gpu.opacity(0.88))
                Text(group.name)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.86))
                    .lineLimit(1)
                Spacer()
                Text("\(group.cards.count)")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(MonitorTheme.Colors.gpu)
                        .matchedGeometryEffect(id: "activeNavPill", in: navNamespace)
                        .shadow(color: MonitorTheme.Colors.gpu.opacity(0.24), radius: 5, y: 2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(draggingCustomTab == group.id ? 0.5 : 1.0)
        .onDrag {
            draggingCustomTab = group.id
            return NSItemProvider(object: "custom:\(group.id.uuidString)" as NSString)
        }
        .onDrop(
            of: [.text],
            delegate: CustomTabDropDelegate(target: group.id, dragging: $draggingCustomTab) { from, to in
                layout.moveCustomTab(dragging: from, to: to)
            }
        )
        .contextMenu {
            Button("重命名 / 更换图标…") {
                editingGroup = group
            }
            Divider()
            Button("删除分组", role: .destructive) {
                withAnimation(MonitorTheme.Motion.standard) {
                    layout.deleteCustomTab(id: group.id)
                }
            }
        }
    }

    private var sidebarFooterSummary: some View {
        let modeAccent = MonitorTheme.chargeAccent(for: charge.activeMode)
        return HStack(spacing: 8) {
            Image(systemName: charge.activeMode.symbolName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(modeAccent)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 1) {
                Text(charge.snapshot.map { "\($0.percentage)% · \(charge.activeMode.displayName)" } ?? charge.activeMode.displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                Text(charge.snapshot?.statusText ?? "读取电池状态…")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private var topTabBar: some View {
        HStack(spacing: 10) {
            // 为 macOS 红绿灯留出左侧安全边距。
            Color.clear
                .frame(width: 68, height: 1)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(layout.visibleBuiltinTabs) { page in
                        topBuiltinPill(page)
                    }

                    if !layout.config.customTabs.isEmpty {
                        Rectangle()
                            .fill(MonitorTheme.Colors.hairlineStrong)
                            .frame(width: 1, height: 16)
                            .padding(.horizontal, 4)

                        ForEach(layout.config.customTabs) { group in
                            topCustomPill(group)
                        }
                    }

                    Button {
                        showCreateGroupSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(
                                Circle()
                                    .fill(MonitorTheme.Colors.subtleSurface)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("新建自定义分组")
                    .padding(.leading, 4)
                }
                .padding(.vertical, 4)
            }

            Spacer(minLength: 4)
        }
        .padding(.trailing, 14)
        .frame(height: 46)
        .background(.ultraThinMaterial)
    }

    private func topBuiltinPill(_ page: BuiltinPage) -> some View {
        let dest = TabDestination.builtin(page)
        let isSelected = layout.selectedDestination == dest
        let canHide = layout.visibleBuiltinTabs.count > 1

        return Button {
            selectDestination(dest)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: page.symbolName)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(page.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.84))
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background {
                if isSelected {
                    Capsule(style: .continuous)
                        .fill(MonitorTheme.Colors.cpu)
                        .matchedGeometryEffect(id: "activeNavPill", in: navNamespace)
                        .shadow(color: MonitorTheme.Colors.cpu.opacity(0.24), radius: 4, y: 1.5)
                }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(draggingBuiltinTab == page ? 0.5 : 1.0)
        .onDrag {
            draggingBuiltinTab = page
            return NSItemProvider(object: "builtin:\(page.rawValue)" as NSString)
        }
        .onDrop(
            of: [.text],
            delegate: BuiltinTabDropDelegate(target: page, dragging: $draggingBuiltinTab) { from, to in
                layout.moveBuiltinTab(dragging: from, to: to)
            }
        )
        .contextMenu {
            Button("隐藏「\(page.title)」") {
                withAnimation(MonitorTheme.Motion.standard) {
                    layout.toggleTabVisibility(page)
                }
            }
            .disabled(!canHide)
        }
    }

    private func topCustomPill(_ group: CustomTabGroup) -> some View {
        let dest = TabDestination.custom(group.id)
        let isSelected = layout.selectedDestination == dest

        return Button {
            selectDestination(dest)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: group.symbolName)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(group.name)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.84))
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background {
                if isSelected {
                    Capsule(style: .continuous)
                        .fill(MonitorTheme.Colors.gpu)
                        .matchedGeometryEffect(id: "activeNavPill", in: navNamespace)
                        .shadow(color: MonitorTheme.Colors.gpu.opacity(0.24), radius: 4, y: 1.5)
                }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(draggingCustomTab == group.id ? 0.5 : 1.0)
        .onDrag {
            draggingCustomTab = group.id
            return NSItemProvider(object: "custom:\(group.id.uuidString)" as NSString)
        }
        .onDrop(
            of: [.text],
            delegate: CustomTabDropDelegate(target: group.id, dragging: $draggingCustomTab) { from, to in
                layout.moveCustomTab(dragging: from, to: to)
            }
        )
        .contextMenu {
            Button("重命名 / 更换图标…") {
                editingGroup = group
            }
            Divider()
            Button("删除分组", role: .destructive) {
                withAnimation(MonitorTheme.Motion.standard) {
                    layout.deleteCustomTab(id: group.id)
                }
            }
        }
    }

    private func detailColumn(showsTopTrafficLightInset: Bool) -> some View {
        VStack(spacing: 0) {
            detailToolbar
                .padding(.top, showsTopTrafficLightInset ? 20 : 0)
            Divider()
                .overlay(MonitorTheme.Colors.hairline)

            ZStack {
                activePageView
                    .id(layout.selectedDestination)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 6)),
                        removal: .opacity
                    ))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(MonitorTheme.Motion.standard, value: layout.selectedDestination)

            Divider()
                .overlay(MonitorTheme.Colors.hairline)
            bottomStatusBar
        }
    }

    private var detailToolbar: some View {
        HStack(spacing: 8) {
            Image(systemName: currentSymbol)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(MonitorTheme.Colors.cpu)
                .contentTransition(.symbolEffect(.replace))
            Text(currentTitle)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)

            Spacer()

            Button {
                withAnimation(MonitorTheme.Motion.snappy) {
                    monitor.togglePause()
                }
            } label: {
                Label(monitor.isPaused ? "恢复刷新" : "暂停", systemImage: monitor.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .tint(monitor.isPaused ? MonitorTheme.Colors.warning : .secondary)
            .controlSize(.small)
            .help(monitor.isPaused ? "恢复界面实时刷新（后台历史采集持续进行）" : "冻结界面数据以便观察峰值（后台历史采集不中断）")

            Menu {
                ForEach(Self.refreshChoices, id: \.self) { interval in
                    Button {
                        layout.setRefreshInterval(interval)
                    } label: {
                        HStack {
                            Text(intervalLabel(interval))
                            if abs(layout.config.refreshIntervalSeconds - interval) < 0.01 {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Label(intervalLabel(layout.config.refreshIntervalSeconds), systemImage: "timer")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MonitorTheme.Colors.subtleSurface)
            )
            .help("调整采样与界面刷新周期")

            Button {
                withAnimation(MonitorTheme.Motion.standard) {
                    let next: NavigationMode = layout.config.navigationMode == .sidebar ? .topTabs : .sidebar
                    layout.setNavigationMode(next)
                }
            } label: {
                Image(systemName: layout.config.navigationMode == .sidebar ? "rectangle.topthird.inset.filled" : "sidebar.left")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(layout.config.navigationMode == .sidebar ? "切换为顶部标签栏" : "切换为侧边栏")

            Menu {
                ForEach(ThemePreference.allCases) { theme in
                    Button {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            layout.setTheme(theme)
                        }
                    } label: {
                        HStack {
                            Text(theme.title)
                            if layout.config.theme == theme {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: themeSymbol(layout.config.theme))
                    .font(.system(size: 12, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MonitorTheme.Colors.subtleSurface)
            )
            .help("切换外观主题")

            Button {
                showLayoutSettings.toggle()
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("界面、分组与标签显隐设置")
            .popover(isPresented: $showLayoutSettings, arrowEdge: .bottom) {
                LayoutSettingsPopover(
                    layout: layout,
                    monitor: monitor,
                    onCreateCustomTab: {
                        showLayoutSettings = false
                        showCreateGroupSheet = true
                    }
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.bar)
    }

    @ViewBuilder
    private var activePageView: some View {
        switch layout.selectedDestination {
        case .builtin(let page):
            builtinPageView(page)
        case .custom(let groupID):
            if let group = layout.config.customTabs.first(where: { $0.id == groupID }) {
                CustomTabGroupPageView(
                    group: group,
                    monitor: monitor,
                    charge: charge,
                    layout: layout,
                    processVM: processVM
                )
            } else {
                OverviewDashboardView(
                    groupID: nil,
                    cards: layout.config.overviewCards,
                    monitor: monitor,
                    charge: charge,
                    layout: layout,
                    processVM: processVM
                )
            }
        }
    }

    @ViewBuilder
    private func builtinPageView(_ page: BuiltinPage) -> some View {
        switch page {
        case .overview:
            OverviewDashboardView(
                groupID: nil,
                cards: layout.config.overviewCards,
                monitor: monitor,
                charge: charge,
                layout: layout,
                processVM: processVM
            )
        case .performance:
            PerformancePageView(monitor: monitor, layout: layout)
        case .processes:
            ProcessesPageView(viewModel: processVM) { pid in
                connectionVM.searchText = String(pid)
                connectionVM.protocolFilter = nil
                connectionVM.stateFilter = nil
                selectDestination(.builtin(.connections))
                connectionVM.refresh()
            }
        case .history:
            HistoryPageView(viewModel: historyVM)
        case .connections:
            ConnectionsPageView(viewModel: connectionVM)
        case .services:
            ServicesPageView(viewModel: serviceVM)
        case .power:
            PowerControlPageView(monitor: monitor, charge: charge)
        }
    }

    private var bottomStatusBar: some View {
        let sample = monitor.latest
        let cpuText = sample.map { Formatters.percent($0.cpu.totalUsage) } ?? "--"
        let cpuWatts = sample.map { Formatters.watts($0.power.effectiveCpuWatts) } ?? "--"
        let gpuSummaryLabel: String = {
            guard let sample else { return "--" }
            if sample.gpu.sensorAvailable {
                return "\(Formatters.tempC(sample.gpu.temperatureC)) · \(Formatters.watts(sample.gpu.powerWatts))"
            }
            if let hybrid = sample.gpu.hybrid, hybrid.xegfxLoaded {
                if let igpuW = hybrid.igpuPowerWatts {
                    return "G0 \(Formatters.watts(igpuW)) · G1 \(Formatters.watts(sample.gpu.powerWatts))"
                }
                let mhz = hybrid.igpuCoreMhz.map { "\($0) MHz" } ?? "--"
                return "\(mhz) · RTX \(hybrid.dgpuPowerState.displayName)"
            }
            return "\(Formatters.tempC(sample.gpu.temperatureC)) · \(Formatters.watts(sample.gpu.powerWatts))"
        }()
        let memText = sample.map { Formatters.percent($0.memory.usedPercent) } ?? "--"
        let batteryText: String = {
            guard let snap = charge.snapshot ?? sample?.battery else { return "--" }
            if let w = snap.watts, (!snap.isExternalConnected || snap.isCharging || abs(w) >= 0.1) {
                return "\(snap.percentage)% · \(Formatters.watts(w))"
            }
            return "\(snap.percentage)%"
        }()

        return HStack(spacing: 10) {
            StatusPillView(
                text: monitor.isPaused ? "已暂停" : "实时采集",
                tint: monitor.isPaused ? MonitorTheme.Colors.warning : MonitorTheme.Colors.disk,
                showsDot: true
            )

            Group {
                metricSegment("CPU", "\(cpuText) · \(cpuWatts)", MonitorTheme.Colors.cpu)
                separatorDot
                metricSegment("GPU", gpuSummaryLabel, MonitorTheme.Colors.gpu)
                separatorDot
                metricSegment("内存", memText, MonitorTheme.Colors.memory)
                separatorDot
                metricSegment("电池", batteryText, MonitorTheme.chargeAccent(for: charge.activeMode))
            }

            Spacer()

            if monitor.isPasswordlessHelperInstalled {
                StatusPillView(text: "免密", symbolName: "lock.open.fill", tint: MonitorTheme.Colors.disk)
            }

            Text("运行 \(Formatters.duration(seconds: monitor.uptimeSeconds))")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(.bar)
    }

    private func metricSegment(_ label: String, _ value: String, _ tint: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(tint)
                .frame(width: 5, height: 5)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
        }
    }

    private var separatorDot: some View {
        Text("·")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.tertiary)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
    }

    private func selectDestination(_ destination: TabDestination) {
        withAnimation(MonitorTheme.Motion.standard) {
            layout.selectedDestination = destination
        }
    }

    private func triggerInitialLoadIfNeeded(for destination: TabDestination) {
        switch destination {
        case .builtin(.history):
            historyVM.load()
        case .builtin(.connections):
            if connectionVM.connections.isEmpty && !connectionVM.isLoading {
                connectionVM.refresh()
            }
        case .builtin(.services):
            if serviceVM.services.isEmpty && !serviceVM.isLoading {
                serviceVM.refresh()
            }
        default:
            break
        }
    }

    private func intervalLabel(_ seconds: Double) -> String {
        seconds < 1 ? String(format: "%.1fs", seconds) : String(format: "%.0fs", seconds)
    }

    private func themeSymbol(_ theme: ThemePreference) -> String {
        switch theme {
        case .system: return "circle.lefthalf.filled"
        case .dark: return "moon.fill"
        case .light: return "sun.max.fill"
        }
    }
}
