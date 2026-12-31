import SwiftUI
import UniformTypeIdentifiers

struct OverviewDashboardView: View {
    let groupID: UUID?
    let cards: [DashboardCardConfig]
    @ObservedObject var monitor: MonitorStore
    @ObservedObject var charge: ChargeViewModel
    @ObservedObject var layout: LayoutViewModel
    @ObservedObject var processVM: ProcessViewModel

    @State private var draggingCardID: UUID?
    @State private var targetedCardID: UUID?
    @State private var showAddCardPopover: Bool = false

    private var displayedCards: [DashboardCardConfig] {
        layout.isEditingLayout ? cards : cards.filter { !$0.isHidden }
    }

    private func groupedRows(columnCount: Int) -> [[DashboardCardConfig]] {
        var rows: [[DashboardCardConfig]] = []
        var currentRow: [DashboardCardConfig] = []
        var used = 0

        for card in displayedCards {
            let span = min(card.span.columnSpan, columnCount)
            if used + span > columnCount && !currentRow.isEmpty {
                rows.append(currentRow)
                currentRow = []
                used = 0
            }
            currentRow.append(card)
            used += span
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        return rows
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbarBar

            GeometryReader { geo in
                let colCount = geo.size.width >= 960 ? 3 : (geo.size.width >= 640 ? 2 : 1)
                let spacing = MonitorTheme.Metrics.gridSpacing
                let innerWidth = max(0, geo.size.width - MonitorTheme.Metrics.pagePadding * 2)

                ScrollView {
                    if displayedCards.isEmpty {
                        emptyStateView
                    } else {
                        VStack(spacing: spacing) {
                            ForEach(Array(groupedRows(columnCount: colCount).enumerated()), id: \.offset) { _, row in
                                HStack(alignment: .top, spacing: spacing) {
                                    let totalWeight = row.reduce(0) { $0 + min($1.span.columnSpan, colCount) }
                                    let unitWidth = max(
                                        120,
                                        (innerWidth - spacing * CGFloat(max(0, colCount - 1))) / CGFloat(colCount)
                                    )

                                    ForEach(row) { card in
                                        let effectiveSpan = min(card.span.columnSpan, colCount)
                                        let cardWidth = unitWidth * CGFloat(effectiveSpan) + spacing * CGFloat(max(0, effectiveSpan - 1))

                                        cardItem(card)
                                            .frame(width: row.count == 1 && effectiveSpan == colCount ? innerWidth : cardWidth)
                                    }

                                    if totalWeight < colCount {
                                        Spacer(minLength: 0)
                                    }
                                }
                            }
                        }
                        .padding(MonitorTheme.Metrics.pagePadding)
                        .animation(MonitorTheme.Motion.standard, value: displayedCards.map(\.id))
                        .animation(MonitorTheme.Motion.standard, value: displayedCards.map(\.span))
                    }
                }
            }
        }
        .onDisappear {
            draggingCardID = nil
            targetedCardID = nil
        }
    }

    private var toolbarBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(groupID == nil ? "实时监控概览" : "自定义看板")
                    .font(.system(size: 16, weight: .bold))
                Text(monitor.isPaused ? "界面已冻结 · 后台历史持续记录中" : "实时采样 · \(monitor.history.count) 个内存采样点")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if layout.isEditingLayout {
                Button {
                    showAddCardPopover.toggle()
                } label: {
                    Label("添加卡片", systemImage: "plus.circle.fill")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showAddCardPopover, arrowEdge: .bottom) {
                    addCardPopover
                }
                .transition(.scale.combined(with: .opacity))
            }

            Button {
                withAnimation(MonitorTheme.Motion.standard) {
                    layout.isEditingLayout.toggle()
                    if !layout.isEditingLayout {
                        draggingCardID = nil
                        targetedCardID = nil
                    }
                }
            } label: {
                Label(
                    layout.isEditingLayout ? "完成编辑" : "编辑布局",
                    systemImage: layout.isEditingLayout ? "checkmark.circle.fill" : "slider.horizontal.3"
                )
                .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.borderedProminent)
            .tint(layout.isEditingLayout ? MonitorTheme.Colors.batteryConservation : MonitorTheme.Colors.cpu)
            .controlSize(.small)
        }
        .padding(.horizontal, MonitorTheme.Metrics.pagePadding)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.45)
        }
    }

    @ViewBuilder
    private func cardItem(_ card: DashboardCardConfig) -> some View {
        let baseCard = GlassCardView(
            title: card.kind.title,
            symbolName: card.kind.symbolName,
            accent: accentForCard(card.kind),
            isEditing: layout.isEditingLayout,
            isHidden: card.isHidden,
            isDropTargeted: targetedCardID == card.id,
            currentSpan: card.span,
            onSpanChange: { newSpan in
                layout.setCardSpan(in: groupID, cardID: card.id, span: newSpan)
            },
            onToggleHide: {
                withAnimation(MonitorTheme.Motion.standard) {
                    layout.toggleCardHidden(in: groupID, cardID: card.id)
                }
            },
            onRemove: {
                withAnimation(MonitorTheme.Motion.standard) {
                    layout.removeCard(in: groupID, cardID: card.id)
                }
            }
        ) {
            DashboardCardContent(
                card: card,
                monitor: monitor,
                charge: charge,
                processVM: processVM
            )
        }
        .transition(.asymmetric(
            insertion: .scale(scale: 0.94).combined(with: .opacity),
            removal: .scale(scale: 0.92).combined(with: .opacity)
        ))

        if layout.isEditingLayout {
            baseCard
                .onDrag {
                    draggingCardID = card.id
                    return NSItemProvider(object: card.id.uuidString as NSString)
                }
                .onDrop(
                    of: [.text],
                    delegate: DashboardCardDropDelegate(
                        targetID: card.id,
                        draggingID: $draggingCardID,
                        targetedID: $targetedCardID,
                        onMove: { dragging, target in
                            layout.moveCard(in: groupID, dragging: dragging, to: target)
                        }
                    )
                )
        } else {
            baseCard
        }
    }

    private var addCardPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("添加监控卡片")
                .font(.system(size: 13, weight: .semibold))
                .padding(.bottom, 2)

            ForEach(DashboardCardKind.allCases) { kind in
                Button {
                    withAnimation(MonitorTheme.Motion.standard) {
                        layout.addCard(in: groupID, kind: kind)
                    }
                    showAddCardPopover = false
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: kind.symbolName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(accentForCard(kind))
                            .frame(width: 20)
                        Text(kind.title)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text(kind.defaultSpan.label)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(MonitorTheme.Colors.subtleSurface)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 230)
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.grid.2x2")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.tertiary)
            Text("当前视图暂无可见卡片")
                .font(.system(size: 14, weight: .semibold))
            Text("点击右上角“编辑布局”后添加监控卡片")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Button {
                showAddCardPopover = true
                if !layout.isEditingLayout {
                    withAnimation(MonitorTheme.Motion.standard) {
                        layout.isEditingLayout = true
                    }
                }
            } label: {
                Label("添加卡片", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, minHeight: 360)
    }

    private func accentForCard(_ kind: DashboardCardKind) -> Color {
        switch kind {
        case .cpuSummary, .coreGrid: return MonitorTheme.Colors.cpu
        case .gpuSummary: return MonitorTheme.Colors.gpu
        case .powerBreakdown: return MonitorTheme.Colors.power
        case .memorySummary: return MonitorTheme.Colors.memory
        case .diskIO: return MonitorTheme.Colors.disk
        case .networkIO: return MonitorTheme.Colors.network
        case .batteryControl: return MonitorTheme.chargeAccent(for: charge.activeMode)
        case .thermalStatus: return MonitorTheme.temperatureColor(monitor.latest?.power.effectiveCpuTempC)
        case .topProcesses: return MonitorTheme.Colors.warning
        }
    }
}
