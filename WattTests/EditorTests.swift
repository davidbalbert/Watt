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
        if case .text(let buffer) = document.storage { buffer.replaceContents(with: text, language: .plainText) }
        return document
    }

    func testTabsShareDocumentButKeepIndependentSelectionsAndMoveTheirViews() throws {
        let document = try document()
        let controller = EditorWindowController()
        document.addWindowController(controller)
        controller.loadWindowIfNeeded()
        defer { controller.window?.close() }
        XCTAssertEqual(controller.window?.tabbingMode, .disallowed)
        let editor = controller.editor
        let first = try XCTUnwrap(editor.focusedTab)
        editor.open(document, duplicate: true)
        let second = try XCTUnwrap(editor.focusedTab)
        let firstText = try XCTUnwrap((first.controller.view as? NSScrollView)?.documentView as? TextView)
        let secondText = try XCTUnwrap((second.controller.view as? NSScrollView)?.documentView as? TextView)
        secondText.selection = Selection(caretAt: secondText.buffer.endIndex, affinity: .upstream, granularity: .character)
        XCTAssertTrue(firstText.buffer === secondText.buffer)
        XCTAssertEqual(firstText.selection.head, firstText.buffer.startIndex)
        XCTAssertEqual(secondText.selection.head, secondText.buffer.endIndex)
        let left = editor.focusedPane
        let right = editor.split(left, edge: .right, animated: false)
        editor.move(second, from: editor, to: right, at: 0)
        XCTAssertTrue(editor.focusedTab === second)
        XCTAssertTrue(second.controller.view === secondText.enclosingScrollView)
        XCTAssertEqual(secondText.selection.head, secondText.buffer.endIndex)
        editor.focus(direction: .left)
        XCTAssertTrue(editor.focusedPane === left)
        XCTAssertTrue(controller.document === first.document)
    }

    func testTabOrderAndLeadingCloseSlotMirrorTogether() throws {
        let document = try document()
        let controller = EditorWindowController()
        document.addWindowController(controller)
        controller.loadWindowIfNeeded()
        controller.showWindow(nil)
        defer { controller.window?.close() }
        let editor = controller.editor
        for _ in 0..<4 { editor.open(document, duplicate: true) }
        let pane = editor.focusedPane
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            for view in descendants(pane.view) {
                view.userInterfaceLayoutDirection = direction
                view.needsLayout = true
            }
            pane.refresh()
            pane.view.layoutSubtreeIfNeeded()
            let tabs = descendants(pane.view).compactMap { $0 as? DocumentTabView }
            XCTAssertEqual(tabs.count, 5)
            XCTAssertEqual(tabs[0].frame.midX > tabs[1].frame.midX, direction == .rightToLeft)
            let allTabs = try XCTUnwrap(descendants(pane.view).first { $0.accessibilityLabel() == "All Tabs" })
            XCTAssertEqual(allTabs.convert(allTabs.bounds, to: pane.view).midX < pane.view.bounds.midX, direction == .rightToLeft)
            for tab in tabs {
                let close = try XCTUnwrap(tab.subviews.first { $0.accessibilityLabel() == "Close Tab" })
                XCTAssertEqual(close.frame.midX > tab.bounds.midX, direction == .rightToLeft)
            }
            controller.window?.setContentSize(NSSize(width: 180, height: 400))
            controller.window?.displayIfNeeded()
            let viewport = try XCTUnwrap(tabs[0].superview?.superview)
            XCTAssertFalse(tabs[0].convert(tabs[0].bounds, to: viewport).intersects(viewport.bounds))
            controller.window?.setContentSize(NSSize(width: 800, height: 400))
            controller.window?.displayIfNeeded()
            XCTAssertTrue(viewport.bounds.contains(tabs[0].convert(tabs[0].bounds, to: viewport)))
        }
    }

    func testNestedSplitsPreserveResizedPaneGeometry() throws {
        let document = try document()
        let controller = EditorWindowController()
        document.addWindowController(controller)
        controller.loadWindowIfNeeded()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: 1200, height: 800))
        controller.showWindow(nil)
        let editor = controller.editor
        let left = editor.focusedPane
        let right = editor.split(left, edge: .right, animated: false)
        window.displayIfNeeded()
        let split = try XCTUnwrap(left.view.superview as? NSSplitView)
        split.setPosition(360, ofDividerAt: 0)
        let width = left.view.frame.width
        XCTAssertEqual(width, 360, accuracy: 1)
        let lowerRight = editor.split(right, edge: .down, animated: false)
        let lowerLeft = editor.split(left, edge: .down, animated: false)
        window.displayIfNeeded()
        for pane in [left, lowerLeft] { XCTAssertEqual(pane.view.frame.width, width, accuracy: 1) }
        XCTAssertEqual(right.view.frame.width, lowerRight.view.frame.width, accuracy: 1)
        XCTAssertEqual(left.view.frame.height, lowerLeft.view.frame.height, accuracy: 1)
        XCTAssertEqual(right.view.frame.height, lowerRight.view.frame.height, accuracy: 1)
        let ratio = width / (editor.view.bounds.width - split.dividerThickness)
        window.setContentSize(NSSize(width: 1000, height: 700))
        window.displayIfNeeded()
        XCTAssertEqual(left.view.frame.width, (editor.view.bounds.width - split.dividerThickness) * ratio, accuracy: 1)
        for pane in [left, right, lowerLeft, lowerRight] {
            XCTAssertEqual(pane.view.frame.height, (editor.view.bounds.height - split.dividerThickness) / 2, accuracy: 1)
        }
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        for pane in [left, right, lowerLeft, lowerRight] {
            XCTAssertEqual(pane.view.frame.height, (editor.view.bounds.height - split.dividerThickness) / 2, accuracy: 1)
        }
    }

    func testEditingSharedDocumentAdjustsVisibleAndHiddenSelections() throws {
        let cases: [(NSRange, String, Int, NSRange, NSRange)] = [
            // Edit, replacement, old caret, expected caret, expected backwards selection.
            (NSRange(location: 0, length: 0), "😀", 3, NSRange(location: 5, length: 0), NSRange(location: 3, length: 4)),
            (NSRange(location: 3, length: 0), "XY", 3, NSRange(location: 5, length: 0), NSRange(location: 1, length: 6)),
            (NSRange(location: 1, length: 0), "XY", 6, NSRange(location: 8, length: 0), NSRange(location: 3, length: 4)),
            (NSRange(location: 5, length: 0), "XY", 0, NSRange(location: 0, length: 0), NSRange(location: 1, length: 4)),
            (NSRange(location: 2, length: 4), "Q", 4, NSRange(location: 3, length: 0), NSRange(location: 1, length: 1)),
            (NSRange(location: 0, length: 6), "", 7, NSRange(location: 1, length: 0), NSRange(location: 0, length: 0)),
            (NSRange(location: 2, length: 1), "Q", 0, NSRange(location: 0, length: 0), NSRange(location: 1, length: 4))
        ]
        for (edit, replacement, caret, expectedCaret, expectedSelection) in cases {
            let document = try document("abcdef\n")
            let controller = EditorWindowController()
            document.addWindowController(controller)
            controller.loadWindowIfNeeded()
            defer { controller.window?.close() }
            let editor = controller.editor
            let hidden = try XCTUnwrap(editor.focusedTab)
            editor.open(document, duplicate: true)
            let visible = try XCTUnwrap(editor.focusedTab)
            editor.split(editor.focusedPane, edge: .right, animated: false)
            let editing = try XCTUnwrap(editor.focusedTab)
            func textView(_ tab: DocumentTab) throws -> TextView {
                try XCTUnwrap((tab.controller.view as? NSScrollView)?.documentView as? TextView)
            }
            let hiddenText = try textView(hidden), visibleText = try textView(visible), editingText = try textView(editing)
            let buffer = editingText.buffer
            hiddenText.selection = Selection(range: Range(1..<5, in: buffer), affinity: .upstream,
                                             granularity: .word, xOffset: nil, markedRange: nil)
            visibleText.selection = Selection(caretAt: buffer.index(buffer.startIndex, offsetBy: caret),
                                              affinity: .downstream, granularity: .character)
            editingText.insertText(replacement, replacementRange: edit)
            let expected = NSMutableString(string: "abcdef\n")
            expected.replaceCharacters(in: edit, with: replacement)
            XCTAssertEqual(String(buffer.text), expected as String)
            XCTAssertEqual(visibleText.selectedRange(), expectedCaret)
            XCTAssertEqual(hiddenText.selectedRange(), expectedSelection)
            XCTAssertEqual(hiddenText.selection.affinity, .upstream)
            XCTAssertEqual(hiddenText.selection.granularity, .word)
            editor.focusedPane.select(editing)
            editor.pane(containing: hidden)?.select(hidden)
            controller.window?.displayIfNeeded()
        }
    }

    func testOnlyLastViewAsksToCloseAndCancellationPreservesTab() async throws {
        let document = try document()
        document.allowClose = false
        let editor = EditorViewController()
        editor.open(document)
        editor.open(document, duplicate: true)
        let duplicate = try XCTUnwrap(editor.focusedTab)
        let closedDuplicate = await editor.close(duplicate)
        XCTAssertTrue(closedDuplicate)
        XCTAssertEqual(document.closeChecks, 0)
        let last = try XCTUnwrap(editor.focusedTab)
        let closedLast = await editor.close(last)
        XCTAssertFalse(closedLast)
        XCTAssertEqual(document.closeChecks, 1)
        XCTAssertTrue(editor.focusedTab === last)
        XCTAssertEqual(document.documentViewControllers.count, 1)
        document.allowClose = true
        _ = await editor.close(last)
    }

    func testEditedIndicatorsFollowChangesAndSaveInEveryTab() throws {
        func closeButtons(in view: NSView) -> [NSButton] {
            view.subviews.flatMap { child in
                if let button = child as? NSButton, button.accessibilityLabel() == "Close Tab" { return [button] }
                return closeButtons(in: child)
            }
        }
        let defaults = UserDefaults.standard
        let previousMode = defaults.object(forKey: UserDefaults.Keys.autosaveMode)
        defer { defaults.set(previousMode, forKey: UserDefaults.Keys.autosaveMode) }
        for mode: UserDefaults.AutosaveMode in [.manual, .recovery, .inPlace] {
            defaults.autosaveMode = mode
            let document = try document()
            let showsDirtyIndicators = mode != .inPlace
            let editor = EditorViewController()
            _ = editor.view
            editor.open(document)
            editor.open(document, duplicate: true)
            let buttons = closeButtons(in: editor.view)
            XCTAssertEqual(buttons.count, 2)
            XCTAssertTrue(buttons.allSatisfy(\.isHidden), "A detached pane is not focused")
            document.updateChangeCount(.changeDone)
            XCTAssertTrue(buttons.allSatisfy { $0.isHidden == !showsDirtyIndicators })
            XCTAssertTrue(buttons.allSatisfy { ($0.image != nil) == showsDirtyIndicators })
            if mode == .recovery {
                let token = document.changeCountToken(for: .autosaveElsewhereOperation)
                document.updateChangeCount(withToken: token, for: .autosaveElsewhereOperation)
                XCTAssertTrue(buttons.allSatisfy { !$0.isHidden && $0.image != nil })
            }
            let token = document.changeCountToken(for: .saveOperation)
            document.updateChangeCount(withToken: token, for: .saveOperation)
            XCTAssertTrue(buttons.allSatisfy { $0.title == "×" && $0.isHidden })
            document.updateChangeCount(.changeDone)
            document.updateChangeCount(.changeUndone)
            XCTAssertTrue(buttons.allSatisfy { $0.title == "×" && $0.isHidden })
            document.updateChangeCount(.changeRedone)
            XCTAssertTrue(buttons.allSatisfy { $0.isHidden == !showsDirtyIndicators })
            XCTAssertTrue(buttons.allSatisfy { ($0.image != nil) == showsDirtyIndicators })
            document.updateChangeCount(.changeCleared)
        }
    }

    func testRecoveryAutosaveLeavesOriginalUnchangedUntilExplicitSave() async throws {
        let defaults = UserDefaults.standard
        let previousMode = defaults.object(forKey: UserDefaults.Keys.autosaveMode)
        defer { defaults.set(previousMode, forKey: UserDefaults.Keys.autosaveMode) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for mode: UserDefaults.AutosaveMode in [.recovery, .inPlace] {
            defaults.autosaveMode = mode
            let url = directory.appendingPathComponent("\(mode.rawValue).txt")
            try "original\n".write(to: url, atomically: true, encoding: .utf8)
            let document = try Document(contentsOf: url, ofType: "public.plain-text")
            defer {
                document.updateChangeCount(.changeCleared)
                document.close()
            }
            if case .text(let buffer) = document.storage {
                buffer.replaceContents(with: "changed αβ\n", language: .plainText)
            }
            document.updateChangeCount(.changeDone)
            try await document.autosave(withImplicitCancellability: false)
            XCTAssertEqual(try String(contentsOf: url), mode == .inPlace ? "changed αβ\n" : "original\n")
            XCTAssertFalse(document.hasUnautosavedChanges)
            if mode == .recovery {
                let recoveryURL = try XCTUnwrap(document.autosavedContentsFileURL)
                XCTAssertEqual(recoveryURL.pathExtension, "txt")
                let name = recoveryURL.deletingPathExtension().lastPathComponent
                XCTAssertTrue(name.hasPrefix("recovery-"))
                XCTAssertNotNil(UUID(uuidString: String(name.dropFirst("recovery-".count))))
                XCTAssertEqual(try String(contentsOf: recoveryURL), "changed αβ\n")
                let autosaveDirectory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                    .appendingPathComponent("is.dave.Watt/Autosaves", isDirectory: true)
                XCTAssertEqual(recoveryURL.deletingLastPathComponent().resolvingSymlinksInPath(), autosaveDirectory.resolvingSymlinksInPath())
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [url.lastPathComponent])
                XCTAssertTrue(document.isDocumentEdited)
                try await document.save(to: url, ofType: "public.plain-text", for: .saveOperation)
                XCTAssertFalse(FileManager.default.fileExists(atPath: recoveryURL.path))
                XCTAssertNil(document.autosavedContentsFileURL)
            } else {
                try await document.save(to: url, ofType: "public.plain-text", for: .saveOperation)
            }
            XCTAssertEqual(try String(contentsOf: url), "changed αβ\n")
            XCTAssertFalse(document.isDocumentEdited)
        }
    }

    func testRecoveryAutosavesKeepSameNamedAndUntitledDocumentsSeparate() async throws {
        let defaults = UserDefaults.standard
        let previousMode = defaults.object(forKey: UserDefaults.Keys.autosaveMode)
        defaults.autosaveMode = .recovery
        defer { defaults.set(previousMode, forKey: UserDefaults.Keys.autosaveMode) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var documents: [Document] = []
        defer {
            for document in documents {
                document.updateChangeCount(.changeCleared)
                document.close()
            }
        }
        var recoveryURLs: Set<URL> = []
        let longStem = String(repeating: "🦊", count: 60)
        for index in 0..<3 {
            let document: Document
            if index < 2 {
                let folder = directory.appendingPathComponent("\(index)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appendingPathComponent("\(longStem).txt")
                try "original \(index)\n".write(to: url, atomically: true, encoding: .utf8)
                document = try Document(contentsOf: url, ofType: "public.plain-text")
            } else {
                document = try Document(type: "public.plain-text")
            }
            documents.append(document)
            if case .text(let buffer) = document.storage {
                buffer.replaceContents(with: "recovered \(index) β\n", language: .plainText)
            }
            document.updateChangeCount(.changeDone)
            try await document.autosave(withImplicitCancellability: false)
            let recoveryURL = try XCTUnwrap(document.autosavedContentsFileURL)
            if index == 2 {
                let untitledDirectory = recoveryURL.deletingLastPathComponent().resolvingSymlinksInPath()
                XCTAssertFalse(recoveryURLs.contains { $0.deletingLastPathComponent().resolvingSymlinksInPath() == untitledDirectory })
            } else {
                // 53 four-byte characters fit alongside the hyphen, UUID and .txt.
                let prefix = String(repeating: "🦊", count: 53) + "-"
                let name = recoveryURL.deletingPathExtension().lastPathComponent
                XCTAssertTrue(name.hasPrefix(prefix))
                XCTAssertNotNil(UUID(uuidString: String(name.dropFirst(prefix.count))))
                XCTAssertEqual(recoveryURL.pathExtension, "txt")
            }
            XCTAssertTrue(recoveryURLs.insert(recoveryURL).inserted)
        }
        for (index, document) in documents.enumerated() {
            let recoveryURL = try XCTUnwrap(document.autosavedContentsFileURL)
            let recovered = try Document(for: document.fileURL, withContentsOf: recoveryURL, ofType: "public.plain-text")
            XCTAssertEqual(recovered.fileURL, document.fileURL)
            XCTAssertEqual(recovered.autosavedContentsFileURL, recoveryURL)
            if case .text(let buffer) = recovered.storage {
                XCTAssertEqual(String(buffer.text), "recovered \(index) β\n")
                buffer.replaceContents(with: "recovered again \(index)\n", language: .plainText)
            } else {
                XCTFail("Recovery must restore a text buffer")
            }
            recovered.updateChangeCount(.changeDone)
            try await recovered.autosave(withImplicitCancellability: false)
            XCTAssertEqual(recovered.autosavedContentsFileURL, recoveryURL)
            XCTAssertEqual(try String(contentsOf: recoveryURL), "recovered again \(index)\n")
            if let url = document.fileURL {
                XCTAssertEqual(try String(contentsOf: url), "original \(index)\n")
            }
            let savedURL = document.fileURL ?? directory.appendingPathComponent("Saved draft.txt")
            try await recovered.save(to: savedURL, ofType: "public.plain-text", for: .saveOperation)
            XCTAssertEqual(try String(contentsOf: savedURL), "recovered again \(index)\n")
            XCTAssertFalse(FileManager.default.fileExists(atPath: recoveryURL.path))
            recovered.close()
        }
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

    func testRestorationPreservesTreeTabOrderSelectionAndSharedUnsavedDocument() async throws {
        let editor = EditorViewController()
        editor.open(try document("unsaved αβ\n"))
        let left = editor.focusedPane
        let right = editor.split(left, edge: .right, animated: false)
        editor.open(try document("another document\n"), in: right)
        let lower = editor.split(right, edge: .down, animated: false)
        editor.focus(left)
        let snapshot = editor.snapshot()
        let data = try JSONEncoder().encode(snapshot)
        let restored = EditorViewController()
        await restored.restore(try JSONDecoder().decode(EditorViewController.Snapshot.self, from: data))
        XCTAssertEqual(restored.layout, editor.layout)
        XCTAssertEqual(restored.focusedPane.id, left.id)
        XCTAssertEqual(restored.panes[right.id]?.tabs.map(\.id), right.tabs.map(\.id))
        XCTAssertEqual(restored.panes[lower.id]?.selectedTab?.id, lower.selectedTab?.id)
        let a = try XCTUnwrap(restored.panes[left.id]?.selectedTab?.document)
        let b = try XCTUnwrap(restored.panes[right.id]?.tabs.first?.document)
        XCTAssertTrue(a === b)
        if case .text(let buffer) = a.storage { XCTAssertEqual(String(buffer.text), "unsaved αβ\n") }
        else { XCTFail("Restored text document has no buffer") }
        let otherWindow = EditorViewController()
        otherWindow.open(try XCTUnwrap(left.selectedTab).document)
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

    func testUntitledAutosaveAndWindowRestorationShareOneDocumentInEitherOrder() async throws {
        for restoreWindowFirst in [false, true] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Watt-draft-\(UUID()).txt")
            try "Saved draft β\n".write(to: url, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: url) }
            let original = try document("Saved draft β\n")
            let editor = EditorViewController()
            editor.open(original)
            let snapshot = editor.snapshot()
            // AppKit assigns the autosave URL after the window snapshot is encoded.
            original.autosavedContentsFileURL = url
            for tab in editor.tabs { original.removeDocumentViewController(tab.controller) }
            DocumentController.shared.removeDocument(original)
            let restored = EditorViewController()
            if restoreWindowFirst { await restored.restore(snapshot) }
            let (document, error): (NSDocument?, Error?) = await withCheckedContinuation { continuation in
                DocumentController.shared.reopenDocument(for: nil, withContentsOf: url, display: true) { document, _, error in
                    continuation.resume(returning: (document, error))
                }
            }
            XCTAssertNil(error)
            let reopened = try XCTUnwrap(document as? Document)
            if !restoreWindowFirst { await restored.restore(snapshot) }
            XCTAssertTrue(restored.focusedTab?.document === reopened)
            XCTAssertEqual(reopened.editorRestorationID, original.editorRestorationID)
            XCTAssertTrue(reopened.windowControllers.isEmpty, "Recovering a tab must not manufacture a standalone window")
            if case .text(let buffer) = reopened.storage { XCTAssertEqual(String(buffer.text), "Saved draft β\n") }
            else { XCTFail("Recovered draft has no buffer") }
            for tab in restored.tabs { reopened.removeDocumentViewController(tab.controller) }
            reopened.updateChangeCount(.changeCleared)
            reopened.close()
            original.close()
        }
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

    func testRemovingNestedPaneCollapsesOnlyItsParentAndPreservesRatios() throws {
        let a = UUID(), b = UUID(), c = UUID(), root = UUID(), nested = UUID()
        var tree = EditorLayout.split(root, .vertical, 0.3, .pane(a), .split(nested, .horizontal, 0.65, .pane(b), .pane(c)))
        tree.setRatio(0.72, for: nested)
        let encoded = try JSONEncoder().encode(tree)
        XCTAssertEqual(try JSONDecoder().decode(EditorLayout.self, from: encoded), tree)
        XCTAssertEqual(tree.removing(b), .split(root, .vertical, 0.3, .pane(a), .pane(c)))
        XCTAssertEqual(tree.removing(a), .split(nested, .horizontal, 0.72, .pane(b), .pane(c)))
    }
}
