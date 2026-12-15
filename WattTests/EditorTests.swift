import Cocoa
import XCTest
@testable import Watt

@MainActor
final class EditorTests: XCTestCase {
    private class ClosingDocument: Document {
        var closeChecks = 0
        var allowClose = true
        override func canClose() async -> Bool {
            closeChecks += 1
            return allowClose
        }
    }

    private func document(_ text: String = "one\ntwo\nthree\n") throws -> ClosingDocument {
        let document = try ClosingDocument(type: "public.plain-text")
        if case .text(let buffer) = document.storage { buffer.replaceContents(with: Rope(text), language: .plainText) }
        return document
    }

    func testTabsShareDocumentButKeepIndependentSelections() throws {
        let document = try document()
        let controller = EditorWindowController()
        document.addWindowController(controller)
        controller.loadWindowIfNeeded()
        defer { controller.window?.close() }
        XCTAssertEqual(controller.window?.tabbingMode, .disallowed)
        let editor = controller.editor
        let first = try XCTUnwrap(editor.focusedTab)
        let second = editor.createTab(for: document)
        XCTAssertTrue(editor.focusedTab === second)
        XCTAssertTrue(editor.open(document) === first)
        XCTAssertTrue(editor.focusedTab === first)
        XCTAssertEqual(editor.tabs.count, 2)
        editor.select(second)
        let firstText = try XCTUnwrap((first.controller.view as? NSScrollView)?.documentView as? TextView)
        let secondText = try XCTUnwrap((second.controller.view as? NSScrollView)?.documentView as? TextView)
        secondText.selection = Selection(caretAt: secondText.buffer.endIndex, affinity: .upstream, granularity: .character)
        XCTAssertTrue(firstText.buffer === secondText.buffer)
        XCTAssertEqual(firstText.selection.head, firstText.buffer.startIndex)
        XCTAssertEqual(secondText.selection.head, secondText.buffer.endIndex)
        editor.select(first)
        editor.select(second)
        XCTAssertEqual(secondText.selection.head, secondText.buffer.endIndex)
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    func testEnlargingWindowRevealsClippedTabs() throws {
        let document = try document()
        let controller = EditorWindowController()
        document.addWindowController(controller)
        controller.loadWindowIfNeeded()
        controller.showWindow(nil)
        defer { controller.window?.close() }
        let editor = controller.editor
        for _ in 0..<4 { editor.createTab(for: document) }
        let pane = editor.focusedPane
        let first = try XCTUnwrap(descendants(pane.view).compactMap { $0 as? DocumentTabView }.first)
        let viewport = try XCTUnwrap(first.superview?.superview)
        controller.window?.setContentSize(NSSize(width: 180, height: 400))
        controller.window?.displayIfNeeded()
        XCTAssertFalse(first.convert(first.bounds, to: viewport).intersects(viewport.bounds))
        controller.window?.setContentSize(NSSize(width: 800, height: 400))
        controller.window?.displayIfNeeded()
        XCTAssertTrue(viewport.bounds.contains(first.convert(first.bounds, to: viewport)))
    }

    func testTabStripBackfillsAfterClosingAndStopsScrollingWhenTabsFit() throws {
        let document = try document()
        document.displayName = "A"
        let controller = EditorWindowController()
        document.addWindowController(controller)
        controller.showWindow(nil)
        defer { controller.window?.close() }
        let editor = controller.editor
        let pane = editor.focusedPane
        controller.window?.setContentSize(NSSize(width: 310, height: 400))
        editor.createTab(for: document)
        let third = editor.createTab(for: document)
        controller.window?.displayIfNeeded()
        let first = try XCTUnwrap(descendants(pane.view).compactMap { $0 as? DocumentTabView }.first)
        let viewport = try XCTUnwrap(first.superview?.superview)
        XCTAssertFalse(first.convert(first.bounds, to: viewport).intersects(viewport.bounds))
        editor.remove(third)
        controller.window?.displayIfNeeded()
        XCTAssertTrue(viewport.bounds.contains(first.convert(first.bounds, to: viewport)))
        editor.select(editor.tabs[0])
        pane.scrollTabs(by: 1)
        controller.window?.displayIfNeeded()
        XCTAssertTrue(viewport.bounds.contains(first.convert(first.bounds, to: viewport)))
    }

    func testReselectingHiddenTabAfterEditingItsDocument() throws {
        let document = try document("abcdef\n")
        let controller = EditorWindowController()
        document.addWindowController(controller)
        controller.loadWindowIfNeeded()
        defer { controller.window?.close() }
        let editor = controller.editor
        let first = try XCTUnwrap(editor.focusedTab)
        let original = try XCTUnwrap((first.controller.view as? NSScrollView)?.documentView as? TextView)
        original.selection = Selection(range: Range(1..<5, in: original.buffer), affinity: .upstream,
                                       granularity: .word, xOffset: nil, markedRange: nil)
        let second = editor.createTab(for: document)
        let editing = try XCTUnwrap((second.controller.view as? NSScrollView)?.documentView as? TextView)
        editing.insertText("😀", replacementRange: NSRange(location: 0, length: 0))
        editor.select(first)
        controller.window?.displayIfNeeded()
        XCTAssertEqual(original.selectedRange(), NSRange(location: 3, length: 4))
        XCTAssertEqual(String(original.buffer.text), "😀abcdef\n")
    }

    func testOnlyLastViewAsksToCloseAndCancellationPreservesTab() async throws {
        let document = try document()
        document.allowClose = false
        let editor = EditorViewController()
        let last = editor.open(document)
        let duplicate = editor.createTab(for: document)
        XCTAssertNotNil(editor.tabMenu(for: duplicate))
        let closedDuplicate = await editor.close(duplicate)
        XCTAssertTrue(closedDuplicate)
        XCTAssertEqual(document.closeChecks, 0)
        XCTAssertNil(editor.tabMenu(for: duplicate))
        editor.select(duplicate)
        XCTAssertTrue(editor.focusedTab === last)
        let closedLast = await editor.close(last)
        XCTAssertFalse(closedLast)
        XCTAssertEqual(document.closeChecks, 1)
        XCTAssertTrue(editor.focusedTab === last)
        XCTAssertEqual(document.documentViewControllers.count, 1)
        document.allowClose = true
        _ = await editor.close(last)
    }

    func testSwitchingDocumentsUpdatesWindowTitleAndClosingBackgroundKeepsOthers() async throws {
        let first = try document(), second = try document()
        first.fileURL = URL(fileURLWithPath: "/first.txt")
        second.fileURL = URL(fileURLWithPath: "/second.txt")
        let controller = EditorWindowController()
        first.addWindowController(controller)
        controller.loadWindowIfNeeded()
        defer { controller.window?.close() }
        let firstTab = try XCTUnwrap(controller.editor.focusedTab)
        controller.editor.open(second)
        XCTAssertTrue(controller.document === second)
        XCTAssertEqual(controller.window?.representedURL, second.fileURL)
        first.close()
        XCTAssertFalse(controller.editor.tabs.contains(where: { $0 === firstTab }))
        XCTAssertTrue(controller.document === second)
        XCTAssertEqual(second.documentViewControllers.count, 1)
    }

    func testRestorationPreservesTabOrderSelectionAndSharedUnsavedDocument() async throws {
        let editor = EditorViewController()
        let shared = try document("unsaved αβ\n")
        let first = editor.open(shared)
        editor.open(try document("another document\n"))
        editor.createTab(for: shared)
        let pane = editor.focusedPane
        pane.select(first)
        let snapshot = editor.snapshot()
        let data = try JSONEncoder().encode(snapshot)
        let restored = EditorViewController()
        await restored.restore(try JSONDecoder().decode(EditorViewController.Snapshot.self, from: data))
        XCTAssertEqual(restored.layout, .pane(pane.id))
        XCTAssertEqual(restored.focusedPane.id, pane.id)
        XCTAssertEqual(restored.focusedPane.tabs.map(\.id), pane.tabs.map(\.id))
        XCTAssertEqual(restored.focusedTab?.id, first.id)
        let a = try XCTUnwrap(restored.focusedTab?.document)
        let b = try XCTUnwrap(restored.focusedPane.tabs.last?.document)
        XCTAssertTrue(a === b)
        if case .text(let buffer) = a.storage { XCTAssertEqual(String(buffer.text), "unsaved αβ\n") }
        else { XCTFail("Restored text document has no buffer") }
        let otherWindow = EditorViewController()
        otherWindow.open(shared)
        let restoredOtherWindow = EditorViewController()
        await restoredOtherWindow.restore(otherWindow.snapshot())
        XCTAssertTrue(restoredOtherWindow.focusedTab?.document === a)
        for tab in editor.tabs { tab.document.removeDocumentViewController(tab.controller) }
        for tab in otherWindow.tabs { tab.document.removeDocumentViewController(tab.controller) }
        for tab in restoredOtherWindow.tabs { tab.document.removeDocumentViewController(tab.controller) }
        for tab in restored.tabs { tab.document.removeDocumentViewController(tab.controller); tab.document.close() }
    }

    func testRestoringEditedBackgroundFilePreservesUnsavedContents() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Watt-\(UUID()).txt")
        try "On disk\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let editor = EditorViewController()
        let edited = try document("Unsaved background edit β\n")
        edited.fileURL = url
        edited.fileModificationDate = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        edited.updateChangeCount(.changeDone)
        editor.open(edited)
        editor.open(try document("Focused tab\n"))
        let snapshot = editor.snapshot()
        for tab in editor.tabs { tab.document.removeDocumentViewController(tab.controller) }
        edited.updateChangeCount(.changeCleared)
        edited.close()

        let restored = EditorViewController()
        await restored.restore(snapshot)
        defer {
            for tab in restored.tabs {
                tab.document.removeDocumentViewController(tab.controller)
                tab.document.updateChangeCount(.changeCleared)
                tab.document.close()
            }
        }
        let background = try XCTUnwrap(restored.focusedPane.tabs.first?.document)
        XCTAssertEqual(background.fileURL, url)
        XCTAssertTrue(background.isDocumentEdited)
        if case .text(let buffer) = background.storage { XCTAssertEqual(String(buffer.text), "Unsaved background edit β\n") }
        else { XCTFail("Restored background document has no buffer") }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "On disk\n")
        XCTAssertFalse(restored.focusedTab?.document === background)
    }

    private func editedSnapshot(at url: URL) throws -> EditorViewController.Snapshot {
        try "Original".write(to: url, atomically: true, encoding: .utf8)
        let edited = try Document(contentsOf: url, ofType: "public.plain-text")
        let editor = EditorViewController()
        editor.open(edited)
        defer { edited.updateChangeCount(.changeCleared); edited.close() }
        try XCTUnwrap(textBuffer(of: edited)).replaceContents(with: "Draft", language: .plainText)
        edited.updateChangeCount(.changeDone)
        return editor.snapshot()
    }

    func testRestoringChangedFileKeepsDiskAndDraftSeparate() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let snapshot = try editedSnapshot(at: url)
        try "Newer".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234567890)], ofItemAtPath: url.path)
        let existing = Set(DocumentController.shared.documents)
        let editor = EditorViewController()
        await editor.restore(snapshot)
        let opened = Set(DocumentController.shared.documents).subtracting(existing).compactMap { $0 as? Document }
        defer { for doc in opened { doc.updateChangeCount(.changeCleared); doc.close() } }
        let file = try XCTUnwrap(opened.first { $0.fileURL == url })
        XCTAssertEqual(String(try XCTUnwrap(textBuffer(of: file)).text), "Newer")
        XCTAssertFalse(file.isDocumentEdited)
        let draft = try XCTUnwrap(opened.first { $0.fileURL == nil })
        XCTAssertTrue(draft.isDocumentEdited)
        XCTAssertEqual(String(try XCTUnwrap(textBuffer(of: draft)).text), "Draft")
    }

    func testRestoringMissingFileKeepsDraft() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        let snapshot = try editedSnapshot(at: url)
        try FileManager.default.removeItem(at: url)
        let editor = EditorViewController()
        await editor.restore(snapshot)
        let draft = try XCTUnwrap(editor.focusedTab?.document)
        defer { draft.updateChangeCount(.changeCleared); draft.close() }
        XCTAssertNil(draft.fileURL)
        XCTAssertTrue(draft.isDocumentEdited)
        XCTAssertEqual(String(try XCTUnwrap(textBuffer(of: draft)).text), "Draft")
    }

    func testRestoreKeepsTabOpenedWhileReadingFile() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let snapshot = try editedSnapshot(at: url)
        let editor = EditorViewController()
        let newDocument = try document("New tab")
        let insertion = Task { @MainActor in
            XCTAssertTrue(editor.tabs.isEmpty)
            return editor.open(newDocument)
        }
        await editor.restore(snapshot)
        let inserted = await insertion.value
        defer { for tab in editor.tabs { tab.document.updateChangeCount(.changeCleared); tab.document.close() } }
        XCTAssertEqual(editor.tabs.count, 2)
        XCTAssertTrue(editor.focusedTab === inserted)
        XCTAssertTrue(inserted.controller.document === newDocument)
    }

    func testRestoringSidebarKeepsSelectedDuplicate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("file.txt")
        try "Text".write(to: url, atomically: true, encoding: .utf8)
        let folder = try WorkspaceFolderDocument(contentsOf: root, ofType: "public.folder")
        let controller = WorkspaceWindowController(workspaceDocument: folder)
        folder.addWindowController(controller)
        controller.showWindow(nil)
        defer { controller.window?.close() }
        let editor = controller.editor
        _ = await editor.open(url)
        let duplicate = editor.createTab(for: try XCTUnwrap(editor.focusedTab?.document))
        await editor.restore(editor.snapshot())
        NotificationCenter.default.post(name: WorkspaceWindowController.didRestoreOpenDocument, object: controller)
        await Task { @MainActor in }.value
        XCTAssertEqual(controller.workspaceViewController.browserViewController.outlineView.selectedRow, 0)
        XCTAssertEqual(editor.focusedTab?.id, duplicate.id)
    }

    func testUnclaimedUntitledRecoveryShowsOneWindow() throws {
        let controller = DocumentController.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Watt-orphan-\(UUID()).txt")
        let text = "Only the autosave has this draft β\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
        let id = UUID()
        DocumentController.autosavedDocumentIDs[url.path] = id.uuidString
        defer {
            DocumentController.autosavedDocumentIDs.removeValue(forKey: url.path)
            try? FileManager.default.removeItem(at: url)
        }

        var recovered: Document?
        defer {
            recovered?.updateChangeCount(.changeCleared)
            recovered?.close()
        }
        for display in [false, true, true] {
            controller.reopenDocument(for: nil, withContentsOf: url, display: display) { document, alreadyOpen, error in
                XCTAssertNil(error)
                XCTAssertTrue(alreadyOpen, "Watt, not AppKit, is responsible for the window")
                if let recovered { XCTAssertTrue(document === recovered) }
                recovered = document as? Document
            }
            let document = try XCTUnwrap(recovered)
            XCTAssertEqual(document.editorRestorationID, id)
            XCTAssertEqual(String(try XCTUnwrap(textBuffer(of: document)).text), text)
            XCTAssertEqual(document.windowControllers.count, display ? 1 : 0)
            if display { XCTAssertTrue(document.windowControllers.first?.window?.isVisible == true) }
        }
    }

    func testUntitledAutosaveAndWindowRestorationShareOneDocumentInEitherOrder() async throws {
        try await checkUntitledRecovery(older: "Saved draft β\n", newer: "Saved draft β\n", recoveryIsNewer: true)
        try await checkUntitledRecovery(older: "Background draft β\n", newer: "Background draft β\n", recoveryIsNewer: true, background: true)
    }

    func testNewerUntitledAutosaveSurvivesWindowRestorationInEitherOrder() async throws {
        try await checkUntitledRecovery(older: "draft α", newer: "draft αβ", recoveryIsNewer: true)
    }

    func testNewerUntitledWindowSnapshotSurvivesRecoveryInEitherOrder() async throws {
        try await checkUntitledRecovery(older: "draft αβ", newer: "draft β", recoveryIsNewer: false)
    }

    private func checkUntitledRecovery(older: String, newer: String, recoveryIsNewer: Bool, background: Bool = false) async throws {
        let controller = try XCTUnwrap(DocumentController.shared as? DocumentController)
        for restoreWindowFirst in [false, true] {
            let context = "window first: \(restoreWindowFirst), recovery newer: \(recoveryIsNewer), background: \(background)"
            let existing = Set(controller.documents)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Watt-draft-\(UUID()).txt")
            defer { try? FileManager.default.removeItem(at: url) }
            let original = try document(older)
            defer { original.close() }
            if !recoveryIsNewer {
                original.autosavedContentsFileURL = url
                let buffer = try XCTUnwrap(textBuffer(of: original))
                buffer.replaceContents(with: Rope(newer), language: buffer.language)
            }
            let editor = EditorViewController()
            editor.open(original)
            if background { editor.open(try document("Selected tab\n")) }
            let snapshot = editor.snapshot()
            // A write can finish after the snapshot even if it captured older text.
            try (recoveryIsNewer ? newer : older).write(to: url, atomically: true, encoding: .utf8)
            if recoveryIsNewer { original.autosavedContentsFileURL = url }
            for tab in editor.tabs { tab.detach() }
            let restored = EditorViewController()
            let secondWindow = EditorViewController()
            defer {
                for tab in restored.tabs + secondWindow.tabs { tab.document.removeDocumentViewController(tab.controller) }
                for document in Set(controller.documents).subtracting(existing) {
                    document.updateChangeCount(.changeCleared)
                    document.close()
                }
            }
            if restoreWindowFirst { await restored.restore(snapshot) }
            // In recovery-first order, AppKit can finish while the editor still
            // has pending tab work. Reconciliation must wait for that work.
            if !restoreWindowFirst { controller.beginRestoringEditor() }
            let (document, alreadyOpen, error): (NSDocument?, Bool, Error?) = await withCheckedContinuation { continuation in
                controller.reopenDocument(for: nil, withContentsOf: url, display: true) { document, alreadyOpen, error in
                    continuation.resume(returning: (document, alreadyOpen, error))
                }
            }
            XCTAssertNil(error, context)
            XCTAssertTrue(alreadyOpen, "AppKit must not make an extra window: \(context)")
            if !restoreWindowFirst {
                XCTAssertTrue(document?.windowControllers.isEmpty == true, context)
                await restored.restore(snapshot)
                controller.finishRestoringEditor()
            }
            let reopened = try XCTUnwrap(document as? Document)
            await secondWindow.restore(snapshot)
            XCTAssertTrue(restored.focusedPane.tabs.first?.document === reopened, context)
            XCTAssertTrue(secondWindow.focusedPane.tabs.first?.document === reopened, context)
            XCTAssertEqual(restored.focusedTab?.document === reopened, !background, context)
            XCTAssertEqual(secondWindow.focusedTab?.document === reopened, !background, context)
            XCTAssertEqual(reopened.editorRestorationID, original.editorRestorationID)
            XCTAssertTrue(reopened.windowControllers.isEmpty, "Recovering a tab must not manufacture a standalone window")
            let claimed = Set((restored.tabs + secondWindow.tabs).map(\.document))
            let copies = Set(controller.documents).subtracting(existing).compactMap { $0 as? Document }.filter { !claimed.contains($0) }
            let currentText = String(try XCTUnwrap(textBuffer(of: reopened)).text)
            if older == newer {
                XCTAssertEqual(currentText, newer, context)
                XCTAssertTrue(copies.isEmpty, "Matching sources must not open a copy: \(context)")
                continue
            }
            XCTAssertEqual(copies.count, 1, context)
            let copy = try XCTUnwrap(copies.first, "Both conflicting versions must survive: \(context)")
            let copyText = String(try XCTUnwrap(textBuffer(of: copy)).text)
            XCTAssertEqual(Set([currentText, copyText]), Set([older, newer]), context)
            XCTAssertNotEqual(copy.editorRestorationID, reopened.editorRestorationID, context)
            XCTAssertEqual((restoreWindowFirst ? copy : reopened).autosavedContentsFileURL, url, context)
            XCTAssertTrue(copy.isDocumentEdited, context)
            XCTAssertEqual(copy.windowControllers.count, 1, context)
        }
    }

    private func textBuffer(of document: Document) -> Buffer? {
        if case .text(let buffer) = document.storage { return buffer }
        return nil
    }

    func testRestoringTwoWindowsOfOneDocumentCreatesDistinctWindows() throws {
        let document = try document()
        let state = NSKeyedArchiver(requiringSecureCoding: true)
        var windows: [NSWindow] = []
        for name in ["EditorWindow first", "EditorWindow second"] {
            document.restoreWindow(withIdentifier: .init(name), state: state) { window, error in
                XCTAssertNil(error)
                if let window { windows.append(window) }
            }
        }
        defer { for window in windows { window.close() } }
        XCTAssertEqual(windows.count, 2)
        XCTAssertFalse(windows[0] === windows[1])
        XCTAssertEqual(document.documentViewControllers.count, 2)
        XCTAssertEqual(windows.map { $0.identifier?.rawValue }, ["EditorWindow first", "EditorWindow second"])
    }
}
