import AppKit
import SwiftUI

struct ServicesPageView: View {
    @ObservedObject var viewModel: ServiceViewModel

    @State private var editingNoteLabel: String?
    @State private var noteDraft: String = ""

    private var orderedServices: [LaunchServiceItem] {
        // 固定置顶项始终排在前面，组内保持字母序。
        viewModel.filteredServices.sorted { lhs, rhs in
            let leftPinned = viewModel.pinnedLabels.contains(lhs.label)
            let rightPinned = viewModel.pinnedLabels.contains(rhs.label)
            if leftPinned != rightPinned { return leftPinned }
            return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbarBar

            if viewModel.isLoading && viewModel.services.isEmpty {
                ProgressView("正在扫描 LaunchAgents / LaunchDaemons…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if orderedServices.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "gearshape.2")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("没有匹配的服务或启动项")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(orderedServices) { item in
                            serviceRow(item)
                        }
                    }
                    .padding(MonitorTheme.Metrics.pagePadding)
                    .animation(MonitorTheme.Motion.standard, value: Array(viewModel.pinnedLabels).sorted())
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
                .padding(.top, 60)
            }
        }
        .animation(MonitorTheme.Motion.snappy, value: viewModel.toastMessage)
        .onAppear {
            viewModel.refresh()
        }
    }

    private var toolbarBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text("服务与启动项")
                    .font(.system(size: 16, weight: .bold))
                StatusPillView(text: "\(orderedServices.count) 项", tint: MonitorTheme.Colors.disk)
                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索 Label / 路径 / 备注", text: $viewModel.searchText)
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
                scopePill(title: "全部范围", selected: viewModel.scopeFilter == nil) {
                    viewModel.scopeFilter = nil
                }
                ForEach(ServiceScope.allCases) { scope in
                    scopePill(title: scope.rawValue, selected: viewModel.scopeFilter == scope) {
                        viewModel.scopeFilter = viewModel.scopeFilter == scope ? nil : scope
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

    private func serviceRow(_ item: LaunchServiceItem) -> some View {
        let isPinned = viewModel.pinnedLabels.contains(item.label)
        let savedNote = viewModel.notes[item.label] ?? ""
        let isEditingNote = editingNoteLabel == item.label

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(MonitorTheme.Motion.standard) {
                        viewModel.togglePin(item.label)
                    }
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isPinned ? MonitorTheme.Colors.power : .secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            Circle().fill(isPinned ? MonitorTheme.Colors.power.opacity(0.14) : MonitorTheme.Colors.subtleSurface)
                        )
                }
                .buttonStyle(.plain)
                .help(isPinned ? "取消置顶" : "置顶服务")

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.label)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        StatusPillView(text: item.scope.rawValue, tint: scopeColor(item.scope))
                        if item.isLoaded {
                            StatusPillView(
                                text: item.pid.map { "运行中 · PID \($0)" } ?? "已加载",
                                tint: MonitorTheme.Colors.disk,
                                showsDot: true
                            )
                        } else if item.isDisabledOverride {
                            StatusPillView(text: "已禁用", tint: MonitorTheme.Colors.warning)
                        } else {
                            StatusPillView(text: "未加载", tint: .secondary)
                        }
                        if item.keepAlive {
                            StatusPillView(text: "KeepAlive", tint: MonitorTheme.Colors.memory)
                        }
                        if item.runAtLoad {
                            StatusPillView(text: "RunAtLoad", tint: MonitorTheme.Colors.cpu)
                        }
                        if let code = item.lastExitStatus, code != 0 {
                            StatusPillView(text: "退出码 \(code)", tint: MonitorTheme.Colors.danger)
                        }
                    }

                    Text(item.programPath ?? item.plistPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Toggle("", isOn: Binding(
                    get: { !item.isDisabledOverride && item.isLoaded },
                    set: { enabled in
                        viewModel.setEnabled(item, enabled: enabled)
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .help("启用或禁用该服务")

                Button {
                    viewModel.restart(item)
                } label: {
                    Label("重启", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                if isEditingNote {
                    TextField("添加本地备注…", text: $noteDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        .onSubmit {
                            commitNote(for: item.label)
                        }
                    Button("保存") {
                        commitNote(for: item.label)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    Button("取消") {
                        withAnimation(MonitorTheme.Motion.snappy) {
                            editingNoteLabel = nil
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                } else {
                    Button {
                        withAnimation(MonitorTheme.Motion.snappy) {
                            noteDraft = savedNote
                            editingNoteLabel = item.label
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "note.text")
                                .font(.system(size: 10))
                            Text(savedNote.isEmpty ? "添加备注…" : savedNote)
                                .font(.system(size: 11))
                                .lineLimit(1)
                        }
                        .foregroundStyle(savedNote.isEmpty ? .tertiary : .secondary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)

                Button {
                    copyText(item.label)
                } label: {
                    Label("复制 Label", systemImage: "doc.on.doc")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)

                Button {
                    let url = URL(fileURLWithPath: item.plistPath)
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label("定位 plist", systemImage: "folder")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
            .padding(.leading, 34)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(isPinned ? MonitorTheme.Colors.power.opacity(0.04) : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(isPinned ? MonitorTheme.Colors.power.opacity(0.32) : MonitorTheme.Colors.hairline, lineWidth: 0.6)
                )
        )
    }

    private func commitNote(for label: String) {
        viewModel.updateNote(label, note: noteDraft.trimmingCharacters(in: .whitespacesAndNewlines))
        withAnimation(MonitorTheme.Motion.snappy) {
            editingNoteLabel = nil
        }
    }

    private func scopePill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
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
                        .fill(selected ? MonitorTheme.Colors.disk : MonitorTheme.Colors.subtleSurface)
                )
        }
        .buttonStyle(.plain)
    }

    private func scopeColor(_ scope: ServiceScope) -> Color {
        switch scope {
        case .userAgent: return MonitorTheme.Colors.cpu
        case .systemAgent: return MonitorTheme.Colors.memory
        case .systemDaemon: return MonitorTheme.Colors.gpu
        }
    }

    private func copyText(_ value: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        viewModel.toastMessage = "已复制：\(value)"
    }
}
