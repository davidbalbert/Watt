import Cocoa
import XCTest
@testable import Watt

@MainActor
final class UndoTests: XCTestCase {
    private func editor(_ text: String = "") throws -> (Document, TextView, UndoManager) {
        let document = try Document(type: "public.plain-text")
        let controller = document.makeDocumentViewController()
        document.addDocumentViewController(controller)
        let view = try XCTUnwrap((controller.view as? NSScrollView)?.documentView as? TextView)
        view.buffer.replaceContents(with: Rope(text), language: .plainText)
        return (document, view, try XCTUnwrap(document.undoManager))
    }

    func testReplacementRestoresUnicodeAndSelectionInBothDirections() throws {
        let (document, view, undo) = try editor("π猫!")
        defer { document.close() }
        view.selection = Selection(anchor: view.buffer.index(at: 2), head: view.buffer.index(at: 1), granularity: .word)
        view.insertText("é👩🏽‍💻", replacementRange: .notFound)
        let caret = view.selectedRange()
        XCTAssertEqual(String(view.buffer.text), "πé👩🏽‍💻!")
        undo.undo()
        XCTAssertEqual(String(view.buffer.text), "π猫!")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 1))
        XCTAssertEqual(view.selection.affinity, .upstream)
        XCTAssertEqual(view.selection.granularity, .word)
        undo.redo()
        XCTAssertEqual(String(view.buffer.text), "πé👩🏽‍💻!")
        XCTAssertEqual(view.selectedRange(), caret)
    }

    func testUndoRemovesOnlyInsertedCombiningScalar() throws {
        let (document, view, undo) = try editor("ex")
        defer { document.close() }
        view.moveRight(nil)
        view.insertText("\u{301}", replacementRange: .notFound)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 2, length: 0))
        undo.undo()
        XCTAssertEqual(String(view.buffer.text), "ex")
        undo.redo()
        XCTAssertEqual(String(view.buffer.text), "éx")
    }

    func testInsertionJoiningFollowingCharacterRestoresCaretOnRedo() throws {
        let (document, view, undo) = try editor("🏽!")
        defer { document.close() }
        view.insertText("👩", replacementRange: .notFound)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 0))
        undo.undo()
        XCTAssertEqual(String(view.buffer.text), "🏽!")
        undo.redo()
        XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 0))
        view.insertText("x", replacementRange: .notFound)
        XCTAssertEqual(String(view.buffer.text), "👩🏽x!")
    }

    func testEmptyCommandEndsTypingWithoutAddingAStep() throws {
        let (document, view, undo) = try editor()
        defer { document.close() }
        view.insertText("a", replacementRange: .notFound)
        view.deleteWordForward(nil)
        view.insertText("b", replacementRange: .notFound)
        undo.undo()
        XCTAssertEqual(String(view.buffer.text), "a")
        undo.undo()
        XCTAssertTrue(view.buffer.isEmpty)
        XCTAssertFalse(undo.canUndo)
    }

    func testUnmarkDoesNotLeaveTypingUnderlinedInOtherPane() throws {
        let document = try Document(type: "public.plain-text")
        let controller = EditorWindowController()
        document.addWindowController(controller)
        controller.loadWindowIfNeeded()
        defer { controller.window?.close() }
        let editor = controller.editor
        let left = try XCTUnwrap((editor.focusedTab?.controller.view as? NSScrollView)?.documentView as? TextView)
        editor.split(editor.focusedPane, edge: .right, animated: false)
        let right = try XCTUnwrap((editor.focusedTab?.controller.view as? NSScrollView)?.documentView as? TextView)
        right.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: .notFound)
        right.unmarkText()
        editor.focus(direction: .left)
        XCTAssertTrue(controller.window?.firstResponder === left)
        left.insertText("x", replacementRange: .notFound)
        XCTAssertEqual(String(left.buffer.text), "kx")
        XCTAssertNil(left.buffer.runs[left.buffer.index(at: 1)].attributes.underlineStyle)
        let undo = try XCTUnwrap(document.undoManager)
        undo.undo()
        XCTAssertEqual(String(left.buffer.text), "k")
        undo.redo()
        XCTAssertEqual(String(left.buffer.text), "kx")
        XCTAssertNil(left.buffer.runs[left.buffer.index(at: 1)].attributes.underlineStyle)
    }

    func testErasingEntireRunLeavesNoEmptyStep() async throws {
        let (document, view, undo) = try editor()
        defer { document.close() }
        view.insertText("a", replacementRange: .notFound)
        await Task.yield()
        XCTAssertTrue(document.isDocumentEdited)
        view.deleteBackward(nil)
        XCTAssertFalse(undo.canUndo)
        await Task.yield()
        XCTAssertFalse(document.isDocumentEdited)
        view.insertText("b", replacementRange: .notFound)
        view.insertNewline(nil)
        await Task.yield()
        view.deleteBackward(nil)
        undo.undo()
        XCTAssertTrue(view.buffer.isEmpty)
        await Task.yield()
        XCTAssertFalse(document.isDocumentEdited)
    }

    func testReturnStartsRunIncludingIndentAndCorrections() throws {
        let (document, view, undo) = try editor()
        defer { document.close() }
        for c in "let x = 1" {
            view.insertText(String(c), replacementRange: .notFound)
            XCTAssertEqual(undo.groupingLevel, 0)
        }
        view.insertNewline(nil)
        view.insertTab(nil)
        view.insertText("猫!", replacementRange: .notFound)
        view.deleteBackward(nil)
        view.insertText("?", replacementRange: .notFound)
        undo.undo()
        XCTAssertEqual(String(view.buffer.text), "let x = 1")
        undo.undo()
        XCTAssertTrue(view.buffer.isEmpty)
        XCTAssertFalse(undo.canUndo)
        undo.redo()
        undo.redo()
        XCTAssertEqual(String(view.buffer.text), "let x = 1\n\t猫?")
    }

    func testDeleteDirectionsAndBackspaceAcrossOriginalText() throws {
        let (document, view, undo) = try editor("é猫🦊β!")
        defer { document.close() }
        view.moveRight(nil)
        view.moveRight(nil)
        view.deleteForward(nil)
        view.deleteForward(nil)
        view.deleteBackward(nil)
        view.deleteBackward(nil)
        view.insertText("x", replacementRange: .notFound)
        XCTAssertEqual(String(view.buffer.text), "x!")
        undo.undo()
        XCTAssertEqual(String(view.buffer.text), "é猫!")
        undo.undo()
        XCTAssertEqual(String(view.buffer.text), "é猫🦊β!")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 2, length: 0))
        undo.redo()
        undo.redo()
        XCTAssertEqual(String(view.buffer.text), "x!")
    }

    func testNavigationAndCommandsBreakTypingOnBothSides() throws {
        let (document, view, undo) = try editor()
        defer { document.close() }
        view.insertText("a", replacementRange: .notFound)
        view.moveLeft(nil)
        view.moveRight(nil)
        view.insertText("b", replacementRange: .notFound)
        view.replaceSubrange(view.selection.range, with: "🦊")
        view.insertText("c", replacementRange: .notFound)
        for expected in ["ab🦊", "ab", "a", ""] {
            undo.undo()
            XCTAssertEqual(String(view.buffer.text), expected)
        }
        undo.redo()
        view.insertText("z", replacementRange: .notFound)
        XCTAssertFalse(undo.canRedo)
        undo.undo()
        XCTAssertEqual(String(view.buffer.text), "a")
    }

    func testOnlyCommittedCompositionEntersHistory() throws {
        let (document, view, undo) = try editor("猫")
        defer { document.close() }
        view.selectAll(nil)
        func mark(_ text: String) {
            view.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: .notFound)
        }
        mark("k")
        mark("ka")
        mark("")
        XCTAssertEqual(String(view.buffer.text), "猫")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 1))
        XCTAssertFalse(undo.canUndo)
        view.insertText("a", replacementRange: .notFound)
        mark("k")
        mark("ka")
        view.insertText("か", replacementRange: .notFound)
        view.insertText("b", replacementRange: .notFound)
        undo.undo()
        XCTAssertEqual(String(view.buffer.text), "猫")
        XCTAssertFalse(undo.canUndo)
        undo.redo()
        XCTAssertEqual(String(view.buffer.text), "aかb")
        XCTAssertFalse(view.hasMarkedText())
        view.moveLeft(nil)
        mark("な")
        _ = document.changeCountToken(for: .autosaveInPlaceOperation)
        XCTAssertEqual(String(view.buffer.text), "aかなb")
        XCTAssertFalse(view.hasMarkedText())
        undo.undo()
        XCTAssertEqual(String(view.buffer.text), "aかb")
    }

    func testSaveEndsTypingAtCleanState() async throws {
        let (document, view, undo) = try editor()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        defer { document.close(); try? FileManager.default.removeItem(at: url) }
        view.insertText("saved", replacementRange: .notFound)
        await Task.yield()
        try await document.save(to: url, ofType: "public.plain-text", for: .saveAsOperation)
        XCTAssertFalse(document.isDocumentEdited)
        view.insertText("!", replacementRange: .notFound)
        await Task.yield()
        XCTAssertTrue(document.isDocumentEdited)
        undo.undo()
        await Task.yield()
        XCTAssertEqual(String(view.buffer.text), "saved")
        XCTAssertFalse(document.isDocumentEdited)
    }

    func testUndoInOtherPaneSurvivesClosingOrigin() async throws {
        let document = try Document(type: "public.plain-text")
        let controller = EditorWindowController()
        document.addWindowController(controller)
        controller.loadWindowIfNeeded()
        defer { controller.window?.close() }
        let editor = controller.editor
        let undo = try XCTUnwrap(document.undoManager)
        func focusedView() throws -> TextView {
            try XCTUnwrap((editor.focusedTab?.controller.view as? NSScrollView)?.documentView as? TextView)
        }
        let left = try focusedView()
        left.insertText("one", replacementRange: .notFound)
        editor.split(editor.focusedPane, edge: .right, animated: false)
        let right = try focusedView()
        right.moveToEndOfDocument(nil)
        right.insertText("two", replacementRange: .notFound)
        let tab = try XCTUnwrap(editor.focusedTab)
        editor.focus(direction: .left)
        left.moveToBeginningOfDocument(nil)
        XCTAssertTrue(left.undoManager === undo)
        undo.undo()
        XCTAssertEqual(String(left.buffer.text), "one")
        XCTAssertEqual(left.selectedRange(), NSRange(location: 3, length: 0))
        XCTAssertTrue(controller.window?.firstResponder === left)
        undo.redo()
        await editor.close(tab)
        undo.undo()
        XCTAssertEqual(String(left.buffer.text), "one")
        undo.undo()
        XCTAssertTrue(left.buffer.isEmpty)
    }
}
