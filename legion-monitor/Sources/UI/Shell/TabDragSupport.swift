import SwiftUI
import UniformTypeIdentifiers

struct BuiltinTabDropDelegate: DropDelegate {
    let target: BuiltinPage
    @Binding var dragging: BuiltinPage?
    let onMove: (BuiltinPage, BuiltinPage) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            onMove(dragging, target)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

struct CustomTabDropDelegate: DropDelegate {
    let target: UUID
    @Binding var dragging: UUID?
    let onMove: (UUID, UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            onMove(dragging, target)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
