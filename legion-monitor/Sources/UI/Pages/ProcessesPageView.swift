import AppKit
import SwiftUI

struct ProcessesPageView: View {
    @ObservedObject var viewModel: ProcessViewModel
    var onInspectConnections: ((Int32) -> Void)? = nil

    @State private var confirmForceKill: ProcessEntry?
    @State private var draftNice: Double = 0
    @State private var flagsMonitor: Any?
    @State private var pausedByControlKey = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbarBar

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    columnHeaderBar
                    processListArea
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let selected = viewModel.selectedProcess {
                    inspectorDrawer(selected)
                        .frame(width: 316)
                        .background(.bar)
                        .overlay(alignment: .leading) {
                            Divider().opacity(0.45)
                        }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                        .onAppear {
                            draftNice = Double(selected.niceValue)
                        }
                        .onChange(of: selected.id) { _, _ in
                            draftNice = Double(selected.niceValue)
                        }
                }
            }
            .animation(MonitorTheme.Motion.drawer, value: viewModel.selectedPid)
        }
        .overlay(alignment: .top) {
            if let toast = viewModel.toastMessage {
                ToastBannerView(message: toast) {
                    withAnimation(MonitorTheme.Motion.snappy) {
                        viewModel.toastMessage = nil
                    }
                }
                .padding(.top, 60)
            }
        }
        .animation(MonitorTheme.Motion.snappy, value: viewModel.toastMessage)
        .onAppear {
            viewModel.start()
            installMonitors()
        }
        .onDisappear {
            removeMonitors()
            viewModel.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if pausedByControlKey {
                pausedByControlKey = false
                viewModel.setPaused(false)
            }
        }
        .confirmationDialog(
            "强制结束进程？",
            isPresented: Binding(
                get: { confirmForceKill != nil },
                set: { if !$0 { confirmForceKill = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = confirmForceKill {
                Button("SIGKILL 强制结束 \(target.name) (PID \(String(target.pid)))", role: .destructive) {
                    viewModel.forceKill(target)
                    confirmForceKill = nil
                }
            }
            Button("取消", role: .cancel) {
                confirmForceKill = nil
            }
        } message: {
            Text("强制结束会立即发送 SIGKILL，未保存的数据可能丢失。")
        }
    }

    private var toolbarBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text("进程管理器")
                    .font(.system(size: 16, weight: .bold))
                StatusPillView(text: "\(viewModel.filteredProcesses.count) 个进程", tint: MonitorTheme.Colors.cpu)

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索名称 / PID / 用户 / 路径", text: $viewModel.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($searchFocused)
                    if !viewModel.searchText.isEmpty {
                        Button {
                            viewModel.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .frame(width: 235)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MonitorTheme.Colors.subtleSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(MonitorTheme.Colors.hairline, lineWidth: 0.6)
                        )
                )

                Button {
                    pausedByControlKey = false
                    viewModel.setPaused(!viewModel.isPaused)
                } label: {
                    Label(viewModel.isPaused ? "恢复刷新" : "暂停", systemImage: viewModel.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .tint(viewModel.isPaused ? MonitorTheme.Colors.warning : nil)
                .controlSize(.small)
                .help("按住 Control 键可临时冻结列表以便点击操作（Cmd+F 聚焦搜索）")

                Button {
                    viewModel.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("立即刷新")
            }

            HStack(spacing: 8) {
                SegmentedPillPicker(
                    options: ProcessViewMode.allCases,
                    selection: viewModel.viewMode,
                    label: { $0.rawValue },
                    tint: { _ in MonitorTheme.Colors.cpu },
                    compact: true
                ) { mode in
                    viewModel.viewMode = mode
                }

                Divider().frame(height: 14)

                HStack(spacing: 5) {
                    categoryPill(title: "全部", selected: viewModel.categoryFilter == nil) {
                        viewModel.categoryFilter = nil
                    }
                    ForEach(ProcessCategory.allCases) { category in
                        categoryPill(title: category.rawValue, selected: viewModel.categoryFilter == category) {
                            viewModel.categoryFilter = viewModel.categoryFilter == category ? nil : category
                        }
                    }
                }

                Spacer(minLength: 4)

                if viewModel.viewMode == .tree {
                    HStack(spacing: 5) {
                        Button("展开全部") {
                            viewModel.expandAllTreeNodes()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        Button("收起全部") {
                            viewModel.collapseAllTreeNodes()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }
            }
        }
        .padding(.horizontal, MonitorTheme.Metrics.pagePadding)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.45)
        }
    }

    private var columnHeaderBar: some View {
        HStack(spacing: 8) {
            sortHeader("进程名称", field: .name, alignment: .leading)
                .frame(minWidth: 165, maxWidth: .infinity, alignment: .leading)
            sortHeader("用户", field: .user, alignment: .leading)
                .frame(width: 68, alignment: .leading)
            sortHeader("PID", field: .pid, alignment: .trailing)
                .frame(width: 56, alignment: .trailing)
            sortHeader("CPU", field: .cpu, alignment: .trailing)
                .frame(width: 66, alignment: .trailing)
            sortHeader("内存", field: .memory, alignment: .trailing)
                .frame(width: 76, alignment: .trailing)
            sortHeader("磁盘 IO", field: .diskIO, alignment: .trailing)
                .frame(width: 76, alignment: .trailing)
            sortHeader("线程", field: .threads, alignment: .trailing)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .background(MonitorTheme.Colors.subtleSurface)
    }

    private var processListArea: some View {
        ScrollView {
            LazyVStack(spacing: 3) {
                if viewModel.viewMode == .grouped {
                    ForEach(ProcessCategory.allCases) { category in
                        let groupItems = viewModel.filteredProcesses.filter { $0.category == category }
                        if !groupItems.isEmpty {
                            HStack(spacing: 6) {
                                Text(category.rawValue)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.secondary)
                                StatusPillView(text: "\(groupItems.count)", tint: categoryColor(category))
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 8)
                            .padding(.bottom, 2)

                            ForEach(groupItems) { entry in
                                processRow(entry, indented: false)
                            }
                        }
                    }
                } else {
                    ForEach(viewModel.filteredProcesses) { entry in
                        processRow(entry, indented: viewModel.viewMode == .tree)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func processRow(_ entry: ProcessEntry, indented: Bool) -> some View {
        let isSelected = viewModel.selectedPid == entry.pid
        let indentWidth = indented ? CGFloat(min(entry.depth, 6)) * 14 : 0
        let hasChildren = indented && entry.childrenCount > 0
        let isCollapsed = viewModel.collapsedPids.contains(entry.pid)
        let cpuTint: Color = entry.cpuPercent >= 60
            ? MonitorTheme.Colors.danger
            : (entry.cpuPercent >= 25 ? MonitorTheme.Colors.power : .primary)

        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                if indentWidth > 0 {
                    Rectangle()
                        .fill(MonitorTheme.Colors.hairlineStrong)
                        .frame(width: 1, height: 14)
                        .padding(.leading, indentWidth - 6)
                }

                if hasChildren {
                    Button {
                        viewModel.toggleTreeNode(entry.pid)
                    } label: {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.plain)
                } else if indented {
                    Color.clear.frame(width: 14, height: 14)
                }

                ProcessIconView(
                    pid: entry.pid,
                    executablePath: entry.executablePath,
                    appBundlePath: entry.appBundlePath,
                    category: entry.category,
                    size: 19
                )

                Text(entry.name)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if hasChildren {
                    Text(verbatim: "(\(entry.childrenCount))")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                }

                if entry.isStopped {
                    StatusPillView(text: "已暂停", tint: MonitorTheme.Colors.warning)
                }
            }
            .frame(minWidth: 165, maxWidth: .infinity, alignment: .leading)

            Text(entry.userName)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 68, alignment: .leading)

            Text(verbatim: "\(entry.pid)")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)

            VStack(alignment: .trailing, spacing: 2) {
                Text(Formatters.percent(entry.cpuPercent))
                    .font(.system(size: 11.5, weight: entry.cpuPercent >= 25 ? .bold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(cpuTint)
                if entry.cpuPercent >= 1.0 {
                    Capsule(style: .continuous)
                        .fill((entry.cpuPercent >= 60 ? MonitorTheme.Colors.danger : MonitorTheme.Colors.cpu).opacity(0.65))
                        .frame(width: max(3, min(CGFloat(entry.cpuPercent) / 100.0 * 44.0, 44.0)), height: 2)
                }
            }
            .frame(width: 66, alignment: .trailing)

            Text(Formatters.bytes(entry.memoryBytes))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .frame(width: 76, alignment: .trailing)

            Text(Formatters.rate(entry.totalDiskBytesPerSec))
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .trailing)

            Text(verbatim: "\(entry.threadCount)")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7.5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? MonitorTheme.Colors.cpu.opacity(0.14) : MonitorTheme.Colors.cardFill.opacity(0.32))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(isSelected ? MonitorTheme.Colors.cpu.opacity(0.55) : MonitorTheme.Colors.hairline.opacity(0.45), lineWidth: isSelected ? 1 : 0.4)
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            withAnimation(MonitorTheme.Motion.snappy) {
                viewModel.selectedPid = isSelected ? nil : entry.pid
            }
        }
        .contextMenu {
            Button("复制 PID (\(String(entry.pid)))") {
                copyToClipboard("\(entry.pid)")
            }
            if !entry.executablePath.isEmpty {
                Button("复制可执行路径") {
                    copyToClipboard(entry.executablePath)
                }
                Button("在访达中显示") {
                    viewModel.revealInFinder(entry)
                }
            }
            if let onInspectConnections {
                Button("查看该进程网络连接") {
                    onInspectConnections(entry.pid)
                }
            }
            Divider()
            Button(entry.isStopped ? "恢复运行 (CONT)" : "暂停进程 (STOP)") {
                viewModel.toggleSuspend(entry)
            }
            Button("结束进程 (TERM)") {
                viewModel.terminate(entry)
            }
            Button("强制结束 (KILL)", role: .destructive) {
                confirmForceKill = entry
            }
        }
    }

    private func inspectorDrawer(_ entry: ProcessEntry) -> some View {
        let detail = viewModel.selectedDetail?.pid == entry.pid ? viewModel.selectedDetail : nil
        let cpuSeries = [
            ChartSeries(
                id: "sel-proc-cpu",
                label: "CPU %",
                color: MonitorTheme.Colors.cpu,
                points: viewModel.selectedCpuHistory
            )
        ]

        return ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .top, spacing: 10) {
                    ProcessIconView(
                        pid: entry.pid,
                        executablePath: entry.executablePath,
                        appBundlePath: entry.appBundlePath,
                        category: entry.category,
                        size: 38
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.name)
                            .font(.system(size: 14.5, weight: .bold))
                            .lineLimit(2)
                        HStack(spacing: 5) {
                            StatusPillView(text: entry.category.rawValue, tint: categoryColor(entry.category))
                            StatusPillView(
                                text: entry.isStopped ? "已暂停" : "运行中",
                                tint: entry.isStopped ? MonitorTheme.Colors.warning : MonitorTheme.Colors.disk,
                                showsDot: true
                            )
                        }
                    }
                    Spacer(minLength: 4)
                    Button {
                        withAnimation(MonitorTheme.Motion.drawer) {
                            viewModel.selectedPid = nil
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 7) {
                    inspectorStat("CPU 占用", Formatters.percent(entry.cpuPercent), MonitorTheme.Colors.cpu)
                    inspectorStat("物理内存", Formatters.bytes(entry.memoryBytes), MonitorTheme.Colors.memory)
                    inspectorStat("磁盘读取", Formatters.rate(entry.diskReadBytesPerSec), MonitorTheme.Colors.disk)
                    inspectorStat("磁盘写入", Formatters.rate(entry.diskWriteBytesPerSec), MonitorTheme.Colors.warning)
                }

                if viewModel.selectedCpuHistory.count >= 2 {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("CPU 实时走势")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        SparklineChartView(
                            series: cpuSeries,
                            showsGrid: true,
                            valueFormatter: { Formatters.percent($0) }
                        )
                        .frame(height: 58)
                    }
                    .padding(9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(MonitorTheme.Colors.subtleSurface)
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("基础信息")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    metaRow("PID", "\(entry.pid)")
                    metaRow("父进程 PPID", "\(entry.ppid)")
                    metaRow("所属用户", "\(entry.userName) (\(entry.uid))")
                    metaRow("线程 / 子进程", "\(entry.threadCount) / \(entry.childrenCount)")
                    metaRow("当前优先级 (nice)", "\(entry.niceValue)")
                    if let fd = detail?.openFdCount {
                        metaRow("句柄 / Socket", "\(fd) / \(detail?.openSocketCount ?? 0)")
                    }
                    if let start = entry.startTime {
                        let elapsed = max(0, Date().timeIntervalSince(start))
                        metaRow("运行时长", Formatters.duration(seconds: elapsed))
                    }
                    if let bundle = entry.bundleIdentifier {
                        metaRow("Bundle ID", bundle)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("可执行路径")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Text(entry.executablePath.isEmpty ? "不可用" : entry.executablePath)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .lineLimit(3)
                    }
                    .padding(.top, 2)

                    if let cmd = detail?.commandLine {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("启动命令")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("复制") {
                                    copyToClipboard(cmd)
                                    viewModel.toastMessage = "已复制启动命令"
                                }
                                .buttonStyle(.borderless)
                                .font(.system(size: 9.5))
                            }
                            Text(cmd)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .lineLimit(4)
                        }
                        .padding(.top, 2)
                    }

                    if let cwd = detail?.workingDirectory {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("工作目录")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text(cwd)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .lineLimit(2)
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(MonitorTheme.Colors.subtleSurface)
                )

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("调整优先级 (nice)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(verbatim: "\(Int(draftNice))")
                            .font(.system(size: 11.5, weight: .bold))
                            .monospacedDigit()
                    }
                    Slider(value: $draftNice, in: -20...20, step: 1)
                    HStack(spacing: 5) {
                        ForEach([-10, 0, 5, 15], id: \.self) { preset in
                            Button(action: {
                                draftNice = Double(preset)
                                viewModel.setNice(entry, nice: Int32(preset))
                            }) {
                                Text(verbatim: "\(preset)")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        Spacer()
                        Button("应用") {
                            viewModel.setNice(entry, nice: Int32(draftNice))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(MonitorTheme.Colors.subtleSurface)
                )

                VStack(spacing: 7) {
                    HStack(spacing: 7) {
                        Button {
                            viewModel.toggleSuspend(entry)
                        } label: {
                            Label(entry.isStopped ? "恢复" : "暂停", systemImage: entry.isStopped ? "play.fill" : "pause.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            viewModel.revealInFinder(entry)
                        } label: {
                            Label("访达显示", systemImage: "folder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    HStack(spacing: 7) {
                        Button {
                            copyToClipboard("\(entry.pid)")
                            viewModel.toastMessage = "已复制 PID \(entry.pid)"
                        } label: {
                            Label("复制 PID", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if let onInspectConnections {
                            Button {
                                onInspectConnections(entry.pid)
                            } label: {
                                Label("网络连接", systemImage: "network")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    HStack(spacing: 7) {
                        Button {
                            viewModel.terminate(entry)
                        } label: {
                            Label("结束 (TERM)", systemImage: "xmark.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(MonitorTheme.Colors.warning)
                        .controlSize(.small)

                        Button(role: .destructive) {
                            confirmForceKill = entry
                        } label: {
                            Label("强制结束", systemImage: "bolt.slash.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MonitorTheme.Colors.danger)
                        .controlSize(.small)
                    }
                }
            }
            .padding(14)
        }
    }

    private func sortHeader(_ title: String, field: ProcessSortField, alignment: Alignment) -> some View {
        let active = viewModel.sortField == field
        return Button {
            withAnimation(MonitorTheme.Motion.snappy) {
                viewModel.toggleSort(field)
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if active {
                    Image(systemName: viewModel.sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(active ? MonitorTheme.Colors.cpu : .secondary)
        }
        .buttonStyle(.plain)
        .frame(alignment: alignment)
    }

    private func categoryPill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(MonitorTheme.Motion.snappy) {
                action()
            }
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? .white : .secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(selected ? MonitorTheme.Colors.cpu : MonitorTheme.Colors.subtleSurface)
                )
        }
        .buttonStyle(.plain)
    }

    private func inspectorStat(_ label: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MonitorTheme.Colors.subtleSurface)
        )
    }

    private func metaRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text(verbatim: value)
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
        }
    }

    private func categoryColor(_ category: ProcessCategory) -> Color {
        switch category {
        case .app: return MonitorTheme.Colors.cpu
        case .background: return MonitorTheme.Colors.memory
        case .system: return MonitorTheme.Colors.gpu
        }
    }

    private func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func installMonitors() {
        guard flagsMonitor == nil else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            if event.type == .flagsChanged {
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                // 仅单独按住 Control 时临时冻结，避免 Cmd+Ctrl+Shift+4 截图组合键误触发卡住。
                let onlyControl = flags == .control
                if onlyControl && !viewModel.isPaused {
                    pausedByControlKey = true
                    viewModel.setPaused(true)
                } else if !flags.contains(.control) && pausedByControlKey {
                    pausedByControlKey = false
                    viewModel.setPaused(false)
                }
            } else if event.type == .keyDown,
                      event.modifierFlags.contains(.command),
                      event.charactersIgnoringModifiers?.lowercased() == "f" {
                searchFocused = true
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let flagsMonitor {
            NSEvent.removeMonitor(flagsMonitor)
            self.flagsMonitor = nil
        }
        if pausedByControlKey {
            pausedByControlKey = false
            viewModel.setPaused(false)
        }
    }
}
