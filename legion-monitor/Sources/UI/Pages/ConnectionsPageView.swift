import AppKit
import SwiftUI

struct ConnectionsPageView: View {
    @ObservedObject var viewModel: ConnectionViewModel

    @State private var sortAscending: Bool = true
    @State private var sortKey: SortColumn = .process
    @State private var confirmKillTarget: NetworkConnection?

    private enum SortColumn {
        case process, pid, proto, local, remote, state
    }

    private var availableStates: [String] {
        let states = Set(viewModel.connections.map(\.state)).filter { !$0.isEmpty }
        return states.sorted()
    }

    private var sortedConnections: [NetworkConnection] {
        viewModel.filteredConnections.sorted { lhs, rhs in
            let asc: Bool
            switch sortKey {
            case .process: asc = lhs.processName.localizedCaseInsensitiveCompare(rhs.processName) == .orderedAscending
            case .pid: asc = lhs.pid < rhs.pid
            case .proto: asc = lhs.proto.rawValue < rhs.proto.rawValue
            case .local: asc = lhs.localPort < rhs.localPort
            case .remote: asc = lhs.remotePort < rhs.remotePort
            case .state: asc = lhs.state < rhs.state
            }
            return sortAscending ? asc : !asc
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbarBar
            columnHeaderBar

            if viewModel.isLoading && viewModel.connections.isEmpty {
                ProgressView("正在枚举活跃网络连接…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sortedConnections.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "network.slash")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("没有匹配的活动连接")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(sortedConnections) { conn in
                            connectionRow(conn)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
        .overlay(alignment: .top) {
            if let toast = viewModel.toastMessage {
                ToastBannerView(message: toast) {
                    withAnimation(MonitorTheme.Motion.snappy) {
                        viewModel.toastMessage = nil
                    }
                }
                .padding(.top, 58)
            }
        }
        .animation(MonitorTheme.Motion.snappy, value: viewModel.toastMessage)
        .onAppear {
            viewModel.refresh()
        }
        .confirmationDialog(
            "终止拥有该连接的进程？",
            isPresented: Binding(
                get: { confirmKillTarget != nil },
                set: { if !$0 { confirmKillTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = confirmKillTarget {
                Button("终止 \(target.processName) (PID \(target.pid))", role: .destructive) {
                    viewModel.killOwner(pid: target.pid, name: target.processName)
                    confirmKillTarget = nil
                }
            }
            Button("取消", role: .cancel) {
                confirmKillTarget = nil
            }
        }
    }

    private var toolbarBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text("活跃网络连接")
                    .font(.system(size: 16, weight: .bold))
                StatusPillView(text: "\(sortedConnections.count) 条", tint: MonitorTheme.Colors.network)
                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索进程 / PID / 地址 / 端口", text: $viewModel.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .frame(width: 240)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MonitorTheme.Colors.subtleSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(MonitorTheme.Colors.hairline, lineWidth: 0.6)
                        )
                )

                if !viewModel.searchText.isEmpty || viewModel.protocolFilter != nil || viewModel.stateFilter != nil {
                    Button("清除筛选") {
                        withAnimation(MonitorTheme.Motion.snappy) {
                            viewModel.searchText = ""
                            viewModel.protocolFilter = nil
                            viewModel.stateFilter = nil
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button {
                    viewModel.refresh()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                filterPill(title: "全部协议", selected: viewModel.protocolFilter == nil) {
                    viewModel.protocolFilter = nil
                }
                ForEach(SocketProtocol.allCases) { proto in
                    filterPill(title: proto.rawValue, selected: viewModel.protocolFilter == proto) {
                        viewModel.protocolFilter = viewModel.protocolFilter == proto ? nil : proto
                    }
                }

                Divider().frame(height: 14).padding(.horizontal, 4)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        filterPill(title: "全部状态", selected: viewModel.stateFilter == nil) {
                            viewModel.stateFilter = nil
                        }
                        ForEach(availableStates, id: \.self) { state in
                            filterPill(title: state, selected: viewModel.stateFilter == state) {
                                viewModel.stateFilter = viewModel.stateFilter == state ? nil : state
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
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
            sortHeader("进程", key: .process, alignment: .leading)
                .frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
            sortHeader("PID", key: .pid, alignment: .trailing)
                .frame(width: 62, alignment: .trailing)
            sortHeader("协议", key: .proto, alignment: .center)
                .frame(width: 58, alignment: .center)
            sortHeader("本地端点", key: .local, alignment: .leading)
                .frame(minWidth: 170, maxWidth: 210, alignment: .leading)
            sortHeader("远端端点", key: .remote, alignment: .leading)
                .frame(minWidth: 170, maxWidth: 210, alignment: .leading)
            sortHeader("状态", key: .state, alignment: .center)
                .frame(width: 108, alignment: .center)
            Text("操作")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(MonitorTheme.Colors.subtleSurface)
    }

    private func connectionRow(_ conn: NetworkConnection) -> some View {
        HStack(spacing: 8) {
            Text(conn.processName)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)

            Text("\(conn.pid)")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .trailing)

            StatusPillView(
                text: conn.proto.rawValue,
                tint: conn.proto == .tcp ? MonitorTheme.Colors.network : MonitorTheme.Colors.gpu
            )
            .frame(width: 58, alignment: .center)

            Text("\(conn.localAddress):\(conn.localPort)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(minWidth: 170, maxWidth: 210, alignment: .leading)

            Text(conn.remotePort > 0 ? "\(conn.remoteAddress):\(conn.remotePort)" : "*:*")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(minWidth: 170, maxWidth: 210, alignment: .leading)

            StatusPillView(text: conn.state.isEmpty ? "-" : conn.state, tint: stateColor(conn.state))
                .frame(width: 108, alignment: .center)

            Button {
                confirmKillTarget = conn
            } label: {
                Text("终止")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MonitorTheme.Colors.danger)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .frame(width: 72, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MonitorTheme.Colors.cardFill.opacity(0.6))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(MonitorTheme.Colors.hairline, lineWidth: 0.5)
                )
        )
        .contextMenu {
            Button("复制本地端点") {
                copyText("\(conn.localAddress):\(conn.localPort)")
            }
            if conn.remotePort > 0 {
                Button("复制远端端点") {
                    copyText("\(conn.remoteAddress):\(conn.remotePort)")
                }
            }
            Button("按 PID \(conn.pid) 筛选") {
                viewModel.searchText = String(conn.pid)
            }
            Divider()
            Button("终止 \(conn.processName)", role: .destructive) {
                confirmKillTarget = conn
            }
        }
    }

    private func copyText(_ value: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        viewModel.toastMessage = "已复制：\(value)"
    }

    private func sortHeader(_ title: String, key: SortColumn, alignment: Alignment) -> some View {
        Button {
            withAnimation(MonitorTheme.Motion.snappy) {
                if sortKey == key {
                    sortAscending.toggle()
                } else {
                    sortKey = key
                    sortAscending = true
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if sortKey == key {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(sortKey == key ? MonitorTheme.Colors.network : .secondary)
        }
        .buttonStyle(.plain)
        .frame(alignment: alignment)
    }

    private func filterPill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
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
                        .fill(selected ? MonitorTheme.Colors.network : MonitorTheme.Colors.subtleSurface)
                )
        }
        .buttonStyle(.plain)
    }

    private func stateColor(_ state: String) -> Color {
        let upper = state.uppercased()
        if upper.contains("ESTABLISHED") { return MonitorTheme.Colors.disk }
        if upper.contains("LISTEN") { return MonitorTheme.Colors.cpu }
        if upper.contains("TIME_WAIT") || upper.contains("CLOSE") { return MonitorTheme.Colors.warning }
        return .secondary
    }
}
