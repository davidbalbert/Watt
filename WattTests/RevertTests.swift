import Cocoa
import XCTest
@testable import Watt

@MainActor
final class RevertTests: XCTestCase {
    private func file(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func window(_ document: Document) throws -> TextView {
        let controller = EditorWindowController()
        document.addWindowController(controller)
        controller.loadWindowIfNeeded()
        controller.showWindow(nil)
        let scroll = controller.editor.focusedTab?.controller.view as? NSScrollView
        return try XCTUnwrap(scroll?.documentView as? TextView)
    }

    func testIdenticalReloadPreservesRedo() async throws {
        let url = try file("base")
        let document = try Document(contentsOf: url, ofType: "public.plain-text")
        defer { document.close() }
        let undo = try XCTUnwrap(document.undoManager)
        let view = try window(document)
        view.moveToEndOfDocument(nil)
        view.insertText("!", replacementRange: .notFound)
        await Task.yield()
        undo.undo()
        await Task.yield()
        XCTAssertTrue(undo.canRedo)
        XCTAssertEqual(String(view.buffer.text), "base")

        try "base".write(to: url, atomically: true, encoding: .utf8)
        try document.revert(toContentsOf: url, ofType: "public.plain-text")
        await Task.yield()
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertFalse(undo.canUndo)
        XCTAssertTrue(undo.canRedo)
        undo.redo()
        await Task.yield()
        XCTAssertEqual(String(view.buffer.text), "base!")
        XCTAssertTrue(document.isDocumentEdited)
    }

    func testRevertDuringTypingPreservesHistoryAndCleanPoint() async throws {
        let document = try Document(contentsOf: file("BASE"), ofType: "public.plain-text")
        defer { document.close() }
        let undo = try XCTUnwrap(document.undoManager)
        let view = try window(document)
        view.selectAll(nil)
        view.insertText("FIRST", replacementRange: .notFound)
        view.selectAll(nil)
        for c in "MINE" { view.insertText(String(c), replacementRange: .notFound) }
        await Task.yield()
        XCTAssertTrue(document.isDocumentEdited)
        try document.revert(toContentsOf: file("EXTERNAL"), ofType: "public.plain-text")
        await Task.yield()
        XCTAssertTrue(document.undoManager === undo)
        XCTAssertEqual(undo.groupingLevel, 0)
        XCTAssertTrue(undo.groupsByEvent)
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertEqual(String(view.buffer.text), "EXTERNAL")
        for expected in ["MINE", "FIRST", "BASE"] {
            undo.undo()
            await Task.yield()
            XCTAssertTrue(document.isDocumentEdited)
            XCTAssertEqual(String(view.buffer.text), expected)
        }
        XCTAssertFalse(undo.canUndo)
        for expected in ["FIRST", "MINE", "EXTERNAL"] {
            undo.redo()
            await Task.yield()
            XCTAssertEqual(document.isDocumentEdited, expected != "EXTERNAL")
            XCTAssertEqual(String(view.buffer.text), expected)
        }
        XCTAssertFalse(undo.canRedo)
    }

    func testFailedReadRestoresManagerAndChangeCount() async throws {
        let document = try Document(contentsOf: file("base"), ofType: "public.plain-text")
        defer { document.close() }
        let undo = try XCTUnwrap(document.undoManager)
        let view = try window(document)
        view.moveToEndOfDocument(nil)
        view.insertText("!", replacementRange: .notFound)
        await Task.yield()
        XCTAssertTrue(document.isDocumentEdited)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        XCTAssertThrowsError(try document.revert(toContentsOf: missing, ofType: "public.plain-text"))
        XCTAssertTrue(document.undoManager === undo)
        XCTAssertTrue(document.isDocumentEdited)
        XCTAssertEqual(String(view.buffer.text), "base!")
        undo.undo()
        await Task.yield()
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertEqual(String(view.buffer.text), "base")
        XCTAssertFalse(undo.canUndo)
        XCTAssertThrowsError(try document.revert(toContentsOf: missing, ofType: "public.plain-text"))
        XCTAssertFalse(document.isDocumentEdited)
        undo.redo()
        await Task.yield()
        XCTAssertTrue(document.isDocumentEdited)
        XCTAssertEqual(String(view.buffer.text), "base!")
    }

    func testTwoWindowsRestoreIndependentSelections() async throws {
        let document = try Document(contentsOf: file("π1234猫"), ofType: "public.plain-text")
        defer { document.close() }
        let a = try window(document)
        let b = try window(document)
        a.selection = Selection(anchor: a.buffer.endIndex, head: a.buffer.index(at: 2), granularity: .word)
        b.moveRight(nil)
        try document.revert(toContentsOf: file("x"), ofType: "public.plain-text")
        await Task.yield()
        XCTAssertFalse(document.isDocumentEdited)
        for view in [a, b] {
            view.window?.makeKeyAndOrderFront(nil)
            let manager = try XCTUnwrap(view.undoManager)
            XCTAssertTrue(manager === document.undoManager)
            XCTAssertTrue(NSApp.sendAction(Selector(("undo:")), to: view.window, from: nil))
            await Task.yield()
            XCTAssertTrue(document.isDocumentEdited)
            XCTAssertEqual(String(a.buffer.text), "π1234猫")
            XCTAssertEqual(String(b.buffer.text), "π1234猫")
            XCTAssertEqual(a.selectedRange(), NSRange(location: 2, length: 4))
            XCTAssertEqual(a.selection.affinity, .upstream)
            XCTAssertEqual(b.selectedRange(), NSRange(location: 1, length: 0))
            XCTAssertTrue(NSApp.sendAction(Selector(("redo:")), to: view.window, from: nil))
            await Task.yield()
            XCTAssertFalse(document.isDocumentEdited)
            for editor in [a, b] {
                XCTAssertEqual(String(editor.buffer.text), "x")
                XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 0))
            }
        }
    }

    func testRevertCommitsCompositionWithoutReplayingCandidates() async throws {
        let document = try Document(contentsOf: file("猫"), ofType: "public.plain-text")
        defer { document.close() }
        let view = try window(document)
        let undo = try XCTUnwrap(document.undoManager)
        view.selectAll(nil)
        for candidate in ["k", "か"] {
            view.setMarkedText(candidate, selectedRange: NSRange(location: 1, length: 0), replacementRange: .notFound)
        }
        await Task.yield()
        XCTAssertFalse(document.isDocumentEdited)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        XCTAssertThrowsError(try document.revert(toContentsOf: missing, ofType: "public.plain-text"))
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertFalse(undo.canUndo)
        XCTAssertFalse(document.isDocumentEdited)
        try document.revert(toContentsOf: file("new"), ofType: "public.plain-text")
        await Task.yield()
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertFalse(view.hasMarkedText())
        undo.undo()
        await Task.yield()
        XCTAssertTrue(document.isDocumentEdited)
        XCTAssertEqual(String(view.buffer.text), "か")
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertNil(view.buffer.runs[view.buffer.startIndex].attributes.underlineStyle)
        undo.undo()
        XCTAssertEqual(String(view.buffer.text), "猫")
        XCTAssertFalse(undo.canUndo)
        undo.redo()
        undo.redo()
        await Task.yield()
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertEqual(String(view.buffer.text), "new")
    }
}
