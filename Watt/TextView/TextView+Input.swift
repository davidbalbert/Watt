//
//  TextView+Input.swift
//  Watt
//
//  Created by David Albert on 5/24/23.
//

import Cocoa

extension TextView {
    override func keyDown(with event: NSEvent) {
        NSCursor.setHiddenUntilMouseMoves(true)

        if inputContext?.handleEvent(event) ?? false {
            return
        }

        print("keyDown: inputContext didn't handle this event: \(event)")
    }
}

extension TextView: @MainActor NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        guard let range = getReplacementRange(for: replacementRange) else {
            return
        }

        let attrRope: AttributedRope
        if let attrStr = string as? NSAttributedString {
            attrRope = AttributedRope(attrStr, merging: typingAttributes)
        } else {
            attrRope = AttributedRope(string as! String, attributes: typingAttributes)
        }

        replaceSubrange(range, with: attrRope, kind: .typing)
    }

    override func doCommand(by selector: Selector) {
        print("doCommand(by: #selector(\(selector)))")
        if responds(to: selector) {
            perform(selector, with: nil)
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        print("setMarkedText")
        guard let range = getReplacementRange(for: replacementRange) else {
            return
        }

        // Selection updates during composition must not turn temporary marked-text
        // styling into the attributes used to commit it or start the next composition.
        let attributes = typingAttributes
        defer { typingAttributes = attributes }

        let attrRope: AttributedRope
        if let attrStr = string as? NSAttributedString {
            attrRope = AttributedRope(attrStr, merging: typingAttributes)
        } else {
            attrRope = AttributedRope(string as! String, attributes: typingAttributes.merging(markedTextAttributes))
        }

        guard !attrRope.isEmpty else {
            cancelComposition()
            return
        }
        replaceSubrange(range, with: attrRope, kind: .marked)

        let start = buffer.index(fromOldIndex: range.lowerBound)
        let anchor = buffer.utf16.index(start, offsetBy: selectedRange.lowerBound)
        let head = buffer.utf16.index(anchor, offsetBy: selectedRange.length)

        let markedRange = start..<buffer.utf8.index(at: start.position + attrRope.text.utf8.count)

        if anchor == head {
            selection = Selection(caretAt: anchor, affinity: anchor == buffer.endIndex ? .upstream : .downstream, granularity: .character, xOffset: nil, markedRange: markedRange)
        } else {
            selection = Selection(anchor: anchor, head: head, granularity: .character, xOffset: nil, markedRange: markedRange)
        }
    }

    func unmarkText() {
        guard let composition, let range = selection.markedRange else { return }
        self.composition = nil
        buffer.setAttributes(typingAttributes, in: range)
        selection = selection.unmarked
        composition.after = SavedSelection(selection)
        document?.record(composition)
        needsTextLayout = true
        needsSelectionLayout = true
        needsInsertionPointLayout = true
    }

    func selectedRange() -> NSRange {
        NSRange(selection.range, in: buffer)
    }

    func markedRange() -> NSRange {
        guard let markedRange = selection.markedRange else {
            return .notFound
        }

        return NSRange(markedRange, in: buffer)
    }

    func hasMarkedText() -> Bool {
        selection.markedRange != nil
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let range = Range(range, in: buffer) else {
            return nil
        }

        let documentRange = buffer.documentRange
        if !range.overlaps(documentRange) {
            return nil
        }

        let clamped = range.clamped(to: documentRange)
        actualRange?.pointee = NSRange(clamped, in: buffer)

        return layoutManager.nsAttributedString(for: clamped)
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        // Derived from NSTextView on macOS 13.4. I left out NSTextInsertionUndoable and
        // NSTextInputReplacementRangeAttributeName, which are private.
        return [.font, .underlineStyle, .foregroundColor, .backgroundColor, .underlineColor, .markedClauseSegment, .languageIdentifier, .glyphInfo, .textAlternatives, .attachment]

    }

    var documentVisibleRect: NSRect {
        window?.convertToScreen(convert(clampToTextContainer(visibleRect), to: nil)) ?? .zero
    }

    var unionRectInVisibleSelectedRange: NSRect {
        var rect = CGRect.null
        if selection.isCaret {
            if let caretRect = layoutManager.caretRect(for: selection.head, affinity: selection.affinity) {
                rect = caretRect
            }
        } else {
            layoutManager.layoutSelections { rect = rect.union($0) }
        }
        guard !rect.isNull else { return .zero }
        return window?.convertToScreen(convert(convertFromTextContainer(rect), to: nil)) ?? .zero
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let range = Range(range, in: buffer) else {
            return .zero
        }

        // TODO: We need to deal with affinity if range is empty. It might be asking us for the rect
        // of a caret at the end of a line fragment. Neither firstRect(forRange:) nor
        // enumerateTextSegments(in:type:using:) do anything with affinity at the moment.
        guard let (rect, rectRange) = layoutManager.firstRect(forRange: range) else {
            return .zero
        }

        actualRange?.pointee = NSRange(rectRange, in: buffer)

        // TODO: from the docs:
        //   If the length of aRange is 0 (as it would be if there is nothing
        //   selected at the insertion point), the rectangle coincides with the
        //   insertion point, and its width is 0.
        //
        // We need to verify that rect has a zero width when range.isEmpty. I bet
        // it doesn't.
        let viewRect = convertFromTextContainer(rect)
        let windowRect = convert(viewRect, to: nil)
        let screenRect = window?.convertToScreen(windowRect) ?? .zero

        return screenRect
    }

    func characterIndex(for screenPoint: NSPoint) -> Int {
        guard let window else {
            return NSNotFound
        }

        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let viewPoint = convert(windowPoint, from: nil)
        let point = convertToTextContainer(viewPoint)
        let i = layoutManager.index(for: point)
        return buffer.distance(from: buffer.startIndex, to: i)
    }
}

extension TextView {
    private func getReplacementRange(for proposed: NSRange) -> Range<Buffer.Index>? {
        if proposed != .notFound {
            return Range(proposed, in: buffer)
        }

        return selection.markedRange ?? selection.range
    }

    func discardMarkedText() {
        inputContext?.discardMarkedText()
        breakTypingRun()
    }

    func breakTypingRun() {
        unmarkText()
        document?.typingRun = nil
    }

    func cancelComposition() {
        guard let composition else { return }
        self.composition = nil
        buffer.replaceSubrange(Range(composition.range, in: buffer), with: composition.removed)
        selection = composition.before.restored(in: buffer)
    }

    func replaceSubrange(_ range: Range<Buffer.Index>, with string: String, kind: TextEdit.Kind = .command) {
        replaceSubrange(range, with: AttributedRope(string, attributes: typingAttributes), kind: kind)
    }

    func replaceSubrange(_ subrange: Range<Buffer.Index>, with s: AttributedRope, kind: TextEdit.Kind = .command) {
        if let previous = document?.activeTextView, previous !== self { previous.unmarkText() }
        document?.activeTextView = self
        if composition != nil && (subrange != selection.markedRange || (kind != .marked && kind != .typing)) {
            unmarkText()
        }
        let start = buffer.text.unicodeScalars.index(roundingDown: subrange.lowerBound)
        let end = buffer.text.unicodeScalars.index(roundingDown: subrange.upperBound)
        let r = start..<end
        guard !r.isEmpty || !s.isEmpty else { return }
        let before = SavedSelection(selection)
        let removed = AttributedRope(buffer[r])
        let inserted = start.position..<(start.position + s.text.utf8.count)
        buffer.replaceSubrange(r, with: s)
        if kind == .transpose {
            selection = Selection(range: Range(inserted, in: buffer), affinity: .downstream, granularity: .character, xOffset: nil, markedRange: nil)
        } else {
            let head = buffer.text.index(roundingDown: buffer.utf8.index(at: inserted.upperBound))
            selection = Selection(caretAt: head, affinity: head == buffer.endIndex ? .upstream : .downstream, granularity: .character)
        }
        let edit = TextEdit(range: inserted, removed: composition?.removed ?? removed, before: composition?.before ?? before,
                            after: SavedSelection(selection), kind: kind == .marked ? .typing : kind)
        if kind == .marked {
            composition = edit
        } else {
            composition = nil
            document?.record(edit)
        }
        scrollSelectionToVisible()
    }
}
