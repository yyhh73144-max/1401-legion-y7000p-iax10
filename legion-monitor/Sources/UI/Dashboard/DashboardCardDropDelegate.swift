import SwiftUI
import UniformTypeIdentifiers

struct DashboardCardDropDelegate: DropDelegate {
    let targetID: UUID
    let draggingID: Binding<UUID?>
    let targetedID: Binding<UUID?>
    let onMove: @MainActor (UUID, UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard let currentDragging = draggingID.wrappedValue, currentDragging != targetID else { return }
        targetedID.wrappedValue = targetID
        let moveAction = onMove
        let target = targetID
        Task { @MainActor in
            withAnimation(MonitorTheme.Motion.standard) {
                moveAction(currentDragging, target)
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if targetedID.wrappedValue == targetID {
            targetedID.wrappedValue = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID.wrappedValue = nil
        targetedID.wrappedValue = nil
        return true
    }
}
