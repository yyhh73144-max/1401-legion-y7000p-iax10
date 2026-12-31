import AppKit
import SwiftUI

/// 可拖动侧边栏分隔线：支持悬停高亮、双箭头光标、拖拽实时调整与双击恢复默认宽度。
struct ResizableDividerView: View {
    let currentWidth: Double
    let range: ClosedRange<Double>
    let defaultWidth: Double
    let onChange: (Double, Bool) -> Void

    @State private var isHovered = false
    @State private var isDragging = false
    @State private var dragStartWidth: Double?
    @State private var cursorPushed = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(
                    isDragging
                        ? MonitorTheme.Colors.cpu.opacity(0.85)
                        : (isHovered ? MonitorTheme.Colors.cpu.opacity(0.45) : MonitorTheme.Colors.hairline)
                )
                .frame(width: isDragging ? 2 : (isHovered ? 1.5 : 0.75))
                .animation(MonitorTheme.Motion.snappy, value: isHovered)
                .animation(MonitorTheme.Motion.snappy, value: isDragging)
        }
        .frame(width: 7)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
            updateCursor(active: hovering || isDragging)
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartWidth == nil {
                        dragStartWidth = currentWidth
                        isDragging = true
                        updateCursor(active: true)
                    }
                    let base = dragStartWidth ?? currentWidth
                    let proposed = min(max(base + value.translation.width, range.lowerBound), range.upperBound)
                    onChange(proposed, false)
                }
                .onEnded { _ in
                    dragStartWidth = nil
                    isDragging = false
                    updateCursor(active: isHovered)
                }
        )
        .onTapGesture(count: 2) {
            onChange(defaultWidth, true)
        }
        .help("拖动调整侧边栏宽度 · 双击恢复默认")
        .onDisappear {
            updateCursor(active: false)
        }
    }

    private func updateCursor(active: Bool) {
        if active && !cursorPushed {
            NSCursor.resizeLeftRight.push()
            cursorPushed = true
        } else if !active && cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}
