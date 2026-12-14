import Cocoa

// Rope indexes belong to one revision. Store UTF-8 offsets for replay instead.
struct SavedSelection {
    struct ViewSelection {
        weak var view: TextView?
        let selection: SavedSelection
    }

    let range: Range<Int>
    let affinity: Affinity
    let granularity: Granularity
    var perView: [ViewSelection] = []

    init(_ selection: Selection) {
        range = Range(unvalidatedRange: selection.range)
        affinity = selection.affinity
        granularity = selection.granularity
    }

    func restored(in buffer: Buffer) -> Selection {
        Selection(range: Range(range, in: buffer), affinity: affinity, granularity: granularity,
                  xOffset: nil, markedRange: nil)
    }
}

final class TextEdit {
    enum Kind { case typing, forwardDelete, command, transpose, marked }

    var range: Range<Int>
    var removed: AttributedRope
    let before: SavedSelection
    var after: SavedSelection
    let kind: Kind

    init(range: Range<Int>, removed: AttributedRope, before: SavedSelection, after: SavedSelection, kind: Kind = .command) {
        self.range = range
        self.removed = removed
        self.before = before
        self.after = after
        self.kind = kind
    }

    func appendIfContiguous(_ next: TextEdit) -> Bool {
        guard kind == next.kind, after.range == next.before.range,
              after.range == range.upperBound..<range.upperBound else { return false }
        let start = next.range.lowerBound
        if kind == .forwardDelete {
            guard start == range.upperBound else { return false }
            removed.append(next.removed)
        } else {
            guard start + next.removed.text.utf8.count == range.upperBound else { return false }
            // Backspace can cross the start of a run if a combining scalar
            // joined earlier text. Only restore the part predating this run.
            if start < range.lowerBound {
                let prefix = Range(0..<(range.lowerBound - start), in: next.removed)
                removed.insert(next.removed[prefix], at: removed.startIndex)
            }
        }
        range = min(start, range.lowerBound)..<next.range.upperBound
        after = next.after
        return true
    }
}

extension Document {
    func record(_ edit: TextEdit, in manager: UndoManager? = nil) {
        guard let undoManager = manager ?? undoManager, undoManager.isUndoRegistrationEnabled else { return }
        if let run = typingRun, run.appendIfContiguous(edit) {
            if run.range.isEmpty && run.removed.isEmpty {
                undoManager.removeAllActions(withTarget: run)
                updateChangeCount(.changeUndone)
                typingRun = nil
            }
            return
        }
        typingRun = edit.kind == .typing || edit.kind == .forwardDelete ? edit : nil
        // Close the top-level group now so a save in this same event sees
        // the correct change count. Later keystrokes extend the captured edit.
        let byEvent = undoManager.groupsByEvent
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        registerUndo(edit, in: undoManager)
        undoManager.endUndoGrouping()
        undoManager.groupsByEvent = byEvent
    }

    private func registerUndo(_ edit: TextEdit, in manager: UndoManager) {
        // Capture the edit strongly (UndoManager's target is weak) so a fully
        // erased run can be removed without touching earlier document edits.
        manager.registerUndo(withTarget: edit) { [weak self] _ in
            guard let self, let undoManager, case .text(let buffer) = storage else { return }
            if let view = activeTextView, view.composition != nil {
                view.cancelComposition()
                view.inputContext?.discardMarkedText()
            }
            typingRun = nil
            let range = Range(edit.range, in: buffer)
            let inserted = AttributedRope(buffer[range])
            buffer.replaceSubrange(range, with: edit.removed)
            let end = edit.range.lowerBound + edit.removed.text.utf8.count
            registerUndo(TextEdit(range: edit.range.lowerBound..<end, removed: inserted,
                                  before: edit.after, after: edit.before), in: undoManager)
            if let view = activeTextView, !edit.before.perView.contains(where: { $0.view === view }) {
                view.selection = edit.before.restored(in: buffer)
            }
            for saved in edit.before.perView {
                saved.view?.selection = saved.selection.restored(in: buffer)
            }
            activeTextView?.scrollSelectionToVisible()
        }
    }
}
