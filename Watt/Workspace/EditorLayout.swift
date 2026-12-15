import Foundation

// Geometry only. Documents and AppKit views live outside the tree so changing the
// renderer doesn't change tab ownership or the restoration format.
indirect enum EditorLayout: Codable, Equatable {
    enum Axis: String, Codable {
        case horizontal, vertical
    }

    case pane(UUID)
    case split(UUID, Axis, Double, EditorLayout, EditorLayout)

    var paneIDs: [UUID] {
        switch self {
        case .pane(let id): [id]
        case .split(_, _, _, let first, let second): first.paneIDs + second.paneIDs
        }
    }

    func replacing(_ pane: UUID, with replacement: EditorLayout) -> EditorLayout {
        switch self {
        case .pane(let id): id == pane ? replacement : self
        case .split(let id, let axis, let ratio, let first, let second):
            .split(id, axis, ratio, first.replacing(pane, with: replacement), second.replacing(pane, with: replacement))
        }
    }

    func removing(_ pane: UUID) -> EditorLayout? {
        switch self {
        case .pane(let id): return id == pane ? nil : self
        case .split(let id, let axis, let ratio, let first, let second):
            let a = first.removing(pane), b = second.removing(pane)
            if let a, let b { return .split(id, axis, ratio, a, b) }
            return a ?? b
        }
    }

    mutating func setRatio(_ ratio: Double, for split: UUID) {
        guard case .split(let id, let axis, let oldRatio, var first, var second) = self else { return }
        first.setRatio(ratio, for: split)
        second.setRatio(ratio, for: split)
        self = .split(id, axis, id == split ? min(1, max(0, ratio)) : oldRatio, first, second)
    }
}
