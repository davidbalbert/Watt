import Foundation

// Geometry only. Documents and AppKit views live outside the tree so changing the
// renderer doesn't change tab ownership or the restoration format.
enum EditorLayout: Codable, Equatable {
    case pane(UUID)

    var paneIDs: [UUID] {
        switch self {
        case .pane(let id): [id]
        }
    }
}
