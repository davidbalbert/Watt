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

    func testFocusingAndSelectingInAnotherPanePreservesTabScroll() throws {
        let document = try document()
        let controller = EditorWindowController()
        document.addWindowController(controller)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: 800, height: 500))
        controller.showWindow(nil)
        let editor = controller.editor
        let left = editor.focusedPane
        for _ in 0..<7 { editor.createTab(for: document) }
        let right = editor.split(left, edge: .right, animated: false)
        let rightTab = try XCTUnwrap(right.selectedTab)
        let otherDocument = try self.document("other\n")
        editor.open(otherDocument, in: right)
        editor.focus(left)
        window.displayIfNeeded()

        let tabs = descendants(left.view).compactMap { $0 as? DocumentTabView }
        let strip = try XCTUnwrap(tabs.last?.superview)
        func visibleTabs() -> [UUID] {
            tabs.filter { $0.frame.intersects(strip.visibleRect) }.map(\.tab.id)
        }
        left.scrollTabs(by: -left.tabs.count)
        window.displayIfNeeded()
        let scrolledTabs = visibleTabs()
        XCTAssertEqual(scrolledTabs.first, left.tabs.first?.id)
        XCTAssertFalse(scrolledTabs.contains(try XCTUnwrap(left.selectedTab).id))

        let rightText = try XCTUnwrap((right.documentViewController?.view as? NSScrollView)?.documentView)
        XCTAssertTrue(window.makeFirstResponder(rightText))
        XCTAssertTrue(editor.focusedPane === right)
        XCTAssertEqual(visibleTabs(), scrolledTabs)
        editor.select(rightTab)
        XCTAssertTrue(editor.focusedTab === rightTab)
        XCTAssertTrue(controller.document === document)
        XCTAssertEqual(visibleTabs(), scrolledTabs)
    }

    private final class Drag: NSObject, NSDraggingInfo {
        var draggingLocation = NSPoint.zero
        let draggingPasteboard = NSPasteboard.withUniqueName()
        var draggingSource: Any?
        var draggingDestinationWindow: NSWindow?
        var draggingSourceOperationMask: NSDragOperation = .copy
        var draggedImageLocation = NSPoint.zero
        var draggedImage: NSImage?
        var draggingSequenceNumber = 1
        var draggingFormation: NSDraggingFormation = .none
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        var springLoadingHighlight: NSSpringLoadingHighlight = .none
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                    searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    }

    func testTabStripDrops() async throws {
        let controller = EditorWindowController()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: 800, height: 500))
        controller.showWindow(nil)
        let editor = controller.editor
        let pane = editor.focusedPane
        let document = try document()
        let first = editor.open(document)
        let last = editor.createTab(for: document)
        window.displayIfNeeded()
        func findTab(_ view: NSView) -> DocumentTabView? {
            if let tab = view as? DocumentTabView { return tab }
            return view.subviews.lazy.compactMap(findTab).first
        }
        let tab = try XCTUnwrap(findTab(pane.view))
        let strip = try XCTUnwrap(tab.superview)
        let drag = Drag()
        defer { drag.draggingPasteboard.releaseGlobally() }
        drag.draggingLocation = strip.convert(NSPoint(x: strip.visibleRect.maxX - 5, y: 10), to: nil)
        _ = strip.draggingEntered(drag)
        strip.draggingExited(drag)
        window.displayIfNeeded()
        XCTAssertTrue(strip.visibleRect.intersects(tab.frame))

        pane.select(first)
        window.displayIfNeeded()
        let folder = FileManager.default.temporaryDirectory
        let url = folder.appendingPathComponent("Watt-\(UUID()).txt")
        try "drop".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let existing = folder.appendingPathComponent("Watt-\(UUID()).txt")
        try "existing".write(to: existing, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: existing) }
        await editor.open(existing)
        drag.draggingPasteboard.writeObjects([folder, existing, url] as [NSURL])
        drag.draggingLocation = strip.convert(NSPoint(x: tab.frame.maxX - 20, y: 10), to: nil)
        XCTAssertTrue(strip.performDragOperation(drag))
        for _ in 0..<100 where pane.tabs.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(pane.tabs.count, 4)
        XCTAssertEqual(pane.tabs[1].document.fileURL, url)
        XCTAssertTrue(pane.tabs[2] === last)

        for _ in 0..<12 { editor.createTab(for: document) }
        pane.select(first)
        window.displayIfNeeded()
        drag.draggingLocation = strip.convert(NSPoint(x: strip.visibleRect.maxX - 5, y: 10), to: nil)
        _ = strip.draggingEntered(drag)
        window.displayIfNeeded()
        let initial = strip.visibleRect.minX
        try await Task.sleep(for: .milliseconds(350))
        _ = strip.draggingUpdated(drag)
        window.displayIfNeeded()
        XCTAssertGreaterThan(strip.visibleRect.minX, initial)
        strip.draggingExited(drag)
    }

    func testFileOpenCompletingDuringPaneCollapse() async throws {
        let controller = EditorWindowController()
        controller.loadWindowIfNeeded()
        defer { controller.window?.close() }
        let editor = controller.editor
        let left = editor.focusedPane
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Watt-\(UUID()).txt")
        try "file".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        await editor.open(url)
        let right = editor.split(left, edge: .right, animated: false)
        editor.remove(try XCTUnwrap(right.selectedTab))
        await editor.open(url, in: right, at: 0)
        XCTAssertTrue(editor.focusedPane === left)
        XCTAssertTrue(right.tabs.isEmpty)
        let tab = try XCTUnwrap(left.selectedTab)
        XCTAssertFalse(right.drop(DocumentTabView(tab: tab, pane: left)))
        XCTAssertTrue(editor.tabs.first === tab)
    }

    func testDropIntoEmptyWindowUsesExistingPane() throws {
        let first = EditorWindowController()
        let second = EditorWindowController()
        first.loadWindowIfNeeded()
        second.loadWindowIfNeeded()
        defer { second.window?.close() }
        let tab = first.editor.open(try document())
        let source = DocumentTabView(tab: tab, pane: first.editor.focusedPane)
        let target = second.editor.focusedPane
        XCTAssertTrue(target.drop(source, edge: .left))
        XCTAssertEqual(second.editor.panes.count, 1)
        XCTAssertTrue(target.selectedTab === tab)
    }

    func testTabDropRejectsAnEmptySplitAndTransfersTheViewBetweenWindows() throws {
        let document = try document()
        let first = EditorWindowController()
        let second = EditorWindowController()
        document.addWindowController(first)
        document.addWindowController(second)
        first.loadWindowIfNeeded()
        second.loadWindowIfNeeded()
        defer { second.window?.close() }

        let origin = first.editor.focusedPane
        let tab = try XCTUnwrap(origin.selectedTab)
        let text = try XCTUnwrap((tab.controller.view as? NSScrollView)?.documentView as? TextView)
        text.selection = Selection(caretAt: text.buffer.endIndex, affinity: .upstream, granularity: .character)
        let source = DocumentTabView(tab: tab, pane: origin)
        XCTAssertFalse(origin.drop(source, edge: .left))
        XCTAssertEqual(first.editor.panes.count, 1)
        let target = second.editor.focusedPane
        XCTAssertTrue(target.drop(source, at: 0))
        XCTAssertTrue(target.tabs.first === tab)
        XCTAssertTrue(tab.controller.editor === second.editor)
        XCTAssertNil(first.editor.tabMenu(for: tab))
        XCTAssertNotNil(second.editor.tabMenu(for: tab))
        XCTAssertEqual(document.documentViewControllers.count, 2)
        XCTAssertFalse(target.drop(source, edge: .right), "The old source no longer owns this tab")
        XCTAssertEqual(second.editor.panes.count, 1)

        let moved = DocumentTabView(tab: tab, pane: target)
        XCTAssertFalse(target.drop(moved))
        XCTAssertTrue(target.tabs.first === tab)
        XCTAssertTrue(target.drop(moved, at: 2))
        XCTAssertEqual(target.tabs.count, 2)
        XCTAssertTrue(target.tabs.last === tab)
        XCTAssertTrue(target.drop(moved, edge: .right))
        XCTAssertEqual(second.editor.panes.count, 2)
        XCTAssertTrue(second.editor.focusedTab === tab)
        XCTAssertTrue(tab.controller.view === text.enclosingScrollView)
        XCTAssertEqual(text.selection.head, text.buffer.endIndex)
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

    func testClosingPaneStopsAcceptingTabsBeforeAnimationEnds() throws {
        let editor = EditorViewController()
        editor.open(try document())
        let left = editor.focusedPane
        let right = editor.split(left, edge: .right, animated: false)
        editor.remove(try XCTUnwrap(right.selectedTab))
        editor.focus(direction: .right)
        let tab = editor.open(try document())
        XCTAssertTrue(left.selectedTab === tab)
        XCTAssertEqual(editor.snapshot().layout, .pane(left.id))
        XCTAssertNil(editor.panes[right.id])
    }

    func testRestoringMissingFileCollapsesItsEmptyPane() async throws {
        let editor = EditorViewController()
        editor.open(try document())
        let left = editor.focusedPane
        let right = editor.split(left, edge: .right, animated: false)
        let shared = try XCTUnwrap(right.selectedTab)
        let missing = try document()
        missing.fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        editor.open(missing)
        editor.remove(shared)
        let restored = EditorViewController()
        await restored.restore(editor.snapshot())
        XCTAssertEqual(restored.layout, .pane(left.id))
        XCTAssertEqual(restored.focusedPane.id, left.id)
        XCTAssertNil(restored.panes[right.id])
    }

    func testDirectionalFocusDoesNotSkipTallNeighbor() throws {
        let editor = EditorViewController()
        editor.view.frame.size = NSSize(width: 440, height: 1400)
        editor.open(try document())
        let left = editor.focusedPane
        let middle = editor.split(left, edge: .right, animated: false)
        let right = editor.split(middle, edge: .right, animated: false)
        for pane in [left, right] {
            editor.split(pane, edge: .down, animated: false)
            try XCTUnwrap(pane.view.superview as? NSSplitView).setPosition(110, ofDividerAt: 0)
        }
        editor.focus(left)
        editor.focus(direction: .right)
        XCTAssertTrue(editor.focusedPane === middle)
    }

    func testDividerMouseDownPreservesFocusedPane() throws {
        let controller = EditorWindowController()
        let document = try document()
        document.addWindowController(controller)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        controller.showWindow(nil)
        let editor = controller.editor
        let left = editor.focusedPane
        let right = editor.split(left, edge: .right, animated: false)
        editor.focus(left)
        window.displayIfNeeded()
        let responder = window.firstResponder
        // The divider's hit area extends into the inactive pane.
        let point = right.view.convert(NSPoint(x: 3, y: 100), to: nil)
        let parent = try XCTUnwrap(editor.view.superview)
        XCTAssertTrue(editor.view.hitTest(parent.convert(point, from: nil)) === left.view.superview)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(event(.leftMouseUp), atStart: true)
        NSApp.sendEvent(event(.leftMouseDown))
        XCTAssertTrue(window.firstResponder === responder)
        XCTAssertTrue(editor.focusedPane === left)
    }

    func testNestedSplitsPreserveResizedPaneGeometryAndFocusByDirection() throws {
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
        let rightTab = try XCTUnwrap(right.selectedTab)
        XCTAssertTrue(rightTab.document === document)
        XCTAssertFalse(rightTab === left.selectedTab)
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
        let other = try self.document()
        editor.open(other, in: lowerRight)
        editor.focus(direction: .left)
        XCTAssertTrue(editor.focusedPane === lowerLeft)
        XCTAssertTrue(controller.document === document)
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
            editor.createTab(for: document)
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

    func testChangingSavingModeSkipsDocumentsClosedDuringAnotherSave() async throws {
        final class DelayedDocument: Document {
            var duringSave: (() -> Void)?

            override func save(to url: URL, ofType typeName: String, for operation: NSDocument.SaveOperationType,
                               completionHandler: @escaping (Error?) -> Void) {
                Task { @MainActor in
                    duringSave?()
                    super.save(to: url, ofType: typeName, for: operation, completionHandler: completionHandler)
                }
            }
        }

        let controller = try XCTUnwrap(NSDocumentController.shared as? DocumentController)
        let defaults = UserDefaults.standard
        let previousMode = defaults.autosaveMode
        let previousDelay = controller.autosavingDelay
        defaults.autosaveMode = .manual
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            defaults.autosaveMode = previousMode
            controller.autosavingDelay = previousDelay
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in ["a.txt", "b.txt"] {
            let url = directory.appendingPathComponent(name)
            try "original".write(to: url, atomically: true, encoding: .utf8)
            let doc = try DelayedDocument(contentsOf: url, ofType: "public.plain-text")
            controller.addDocument(doc)
            if case .text(let buffer) = doc.storage { buffer.replaceContents(with: "edited", language: .plainText) }
            doc.updateChangeCount(.changeDone)
        }
        let docs = controller.documents.compactMap { $0 as? DelayedDocument }
        defer { for doc in docs where controller.documents.contains(doc) { doc.close() } }
        let first = try XCTUnwrap(docs.first)
        let second = try XCTUnwrap(docs.last)
        let firstURL = try XCTUnwrap(first.fileURL)
        let secondURL = try XCTUnwrap(second.fileURL)
        first.duringSave = { second.close() }
        await controller.setAutosaveMode(.inPlace)
        XCTAssertFalse(controller.documents.contains(second))
        XCTAssertEqual(try String(contentsOf: firstURL), "edited")
        XCTAssertEqual(try String(contentsOf: secondURL), "original")
    }

    func testChangingSavingModeAppliesToAlreadyOpenNamedAndUntitledDocuments() async throws {
        let defaults = UserDefaults.standard
        let previousMode = defaults.object(forKey: UserDefaults.Keys.autosaveMode)
        let controller = try XCTUnwrap(NSDocumentController.shared as? DocumentController)
        let previousDelay = controller.autosavingDelay
        defaults.autosaveMode = .manual
        defer {
            defaults.set(previousMode, forKey: UserDefaults.Keys.autosaveMode)
            controller.autosavingDelay = previousDelay
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("existing.txt")
        try "original\n".write(to: url, atomically: true, encoding: .utf8)
        let named = try Document(contentsOf: url, ofType: "public.plain-text")
        let draft = try Document(type: "public.plain-text")
        for document in [named, draft] { controller.addDocument(document) }
        defer {
            for document in [named, draft] {
                document.updateChangeCount(.changeCleared)
                document.close()
            }
        }
        func edit(_ document: Document, to text: String) {
            if case .text(let buffer) = document.storage { buffer.replaceContents(with: Rope(text), language: .plainText) }
            document.updateChangeCount(.changeDone)
        }
        edit(named, to: "recovered α\n")
        edit(draft, to: "untitled β\n")
        try await named.autosave(withImplicitCancellability: false)
        XCTAssertNil(named.autosavedContentsFileURL)
        XCTAssertTrue(named.hasUnautosavedChanges)

        await controller.setAutosaveMode(.recovery)
        XCTAssertEqual(controller.autosavingDelay, 5)
        let recoveryURL = try XCTUnwrap(named.autosavedContentsFileURL)
        XCTAssertEqual(try String(contentsOf: url), "original\n")
        XCTAssertEqual(try String(contentsOf: recoveryURL), "recovered α\n")
        XCTAssertFalse(named.hasUnautosavedChanges)
        XCTAssertTrue(named.isDocumentEdited)
        XCTAssertNotNil(draft.autosavedContentsFileURL)

        // The recovery copy is current, so a normal autosave may be a no-op.
        // Enabling automatic saving must still bring the original up to date.
        await controller.setAutosaveMode(.inPlace)
        XCTAssertEqual(try String(contentsOf: url), "recovered α\n")
        XCTAssertFalse(named.isDocumentEdited)
        XCTAssertNil(named.autosavedContentsFileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recoveryURL.path))
        XCTAssertNil(draft.fileURL, "Changing policy must not prompt to name an untitled document")

        await controller.setAutosaveMode(.manual)
        XCTAssertEqual(controller.autosavingDelay, 0)
        edit(named, to: "manual γ\n")
        try await named.autosave(withImplicitCancellability: false)
        XCTAssertEqual(try String(contentsOf: url), "recovered α\n")
        XCTAssertTrue(named.hasUnautosavedChanges)
        await controller.setAutosaveMode(.recovery)
        XCTAssertEqual(try String(contentsOf: url), "recovered α\n")
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(named.autosavedContentsFileURL)), "manual γ\n")
        try await named.save(to: url, ofType: "public.plain-text", for: .saveOperation)
        XCTAssertEqual(try String(contentsOf: url), "manual γ\n")
        XCTAssertNil(named.autosavedContentsFileURL)
    }

    func testSettingsControlsReflectActivePolicyAndKeepFontControlsInPlace() throws {
        let defaults = UserDefaults.standard
        let keys = [UserDefaults.Keys.autosaveMode, UserDefaults.Keys.savesRecoveryCopies, UserDefaults.Keys.editorFontSize]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        defaults.savesRecoveryCopies = true
        defaults.autosaveMode = .manual
        defaults.editorFontSize = 12
        let controller = SettingsWindowController()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        let general = descendants(try XCTUnwrap(window.contentView))
        let recovery = try XCTUnwrap(general.compactMap { $0 as? NSButton }.first { $0.title == "Save recovery copies" })
        XCTAssertEqual(recovery.state, .off)

        let appearance = try XCTUnwrap(window.toolbar?.items.last)
        NSApp.sendAction(try XCTUnwrap(appearance.action), to: appearance.target, from: appearance)
        let controls = descendants(try XCTUnwrap(window.contentView))
        let size = try XCTUnwrap(controls.compactMap { $0 as? NSTextField }.first { $0.isEditable })
        let stepper = try XCTUnwrap(controls.compactMap { $0 as? NSStepper }.first)
        size.doubleValue = 17.5
        size.sendAction(size.action, to: size.target)
        XCTAssertTrue(size.window === window)
        XCTAssertEqual(stepper.doubleValue, 17.5)
        stepper.doubleValue = 18.5
        stepper.sendAction(stepper.action, to: stepper.target)
        XCTAssertEqual(size.doubleValue, 18.5)
        XCTAssertEqual(defaults.editorFontSize, 18.5)
    }

    func testPlainTextUsesCurrentAppearanceAfterEditingAndUndo() throws {
        let document = try document("")
        let controller = EditorWindowController()
        document.addWindowController(controller)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let tab = try XCTUnwrap(controller.editor.focusedTab)
        let text = try XCTUnwrap((tab.controller.view as? NSScrollView)?.documentView as? TextView)
        text.appearance = NSAppearance(named: .darkAqua)
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.selection = Selection(atStartOf: text.buffer)
        text.insertText("Original text", replacementRange: .notFound)
        let undo = try XCTUnwrap(text.undoManager)
        undo.beginUndoGrouping()
        text.insertText("Replacement", replacementRange: NSRange(location: 0, length: 8))
        undo.endUndoGrouping()
        text.appearance = NSAppearance(named: .aqua)
        text.font = .monospacedSystemFont(ofSize: 24, weight: .regular)
        undo.undoNestedGroup()
        let rendered = text.layoutManager.nsAttributedString(for: text.buffer.documentRange)
        XCTAssertEqual(rendered.string, "Original text")
        XCTAssertEqual(rendered.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, text.foregroundColor)
        XCTAssertEqual(rendered.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, text.font)

        text.typingAttributes = .init()
        let marked = NSAttributedString(string: "x", attributes: [.foregroundColor: NSColor.red])
        text.setMarkedText(marked, selectedRange: NSRange(location: 1, length: 0),
                           replacementRange: NSRange(location: 4, length: 0))
        let composing = text.layoutManager.nsAttributedString(for: text.buffer.documentRange)
        XCTAssertEqual(composing.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? NSColor, .red)
        for index in [3, 5] {
            XCTAssertEqual(composing.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor, text.foregroundColor)
        }
    }

    func testAppearanceSettingsUpdateSharedViewsAndNewViewsWithoutEditingDocuments() async throws {
        let defaults = UserDefaults.standard
        let keys = [UserDefaults.Keys.editorFontFamily, UserDefaults.Keys.editorFontSize,
                    UserDefaults.Keys.appearanceMode, UserDefaults.Keys.editorTheme,
                    UserDefaults.Keys.insertionPointStyle]
        let previous = keys.map { defaults.object(forKey: $0) }
        let previousAppearance = NSApp.appearance
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
            NSApp.appearance = previousAppearance
        }
        defaults.appearanceMode = .system
        defaults.editorTheme = .default
        defaults.insertionPointStyle = .system
        let document = try document()
        defer { document.close() }
        let first = document.makeDocumentViewController()
        let second = document.makeDocumentViewController()
        let firstText = try XCTUnwrap((first.view as? NSScrollView)?.documentView as? TextView)
        let secondText = try XCTUnwrap((second.view as? NSScrollView)?.documentView as? TextView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let views = NSStackView(views: [first.view, second.view])
        window.contentView = views
        defer { window.close() }
        firstText.appearance = NSAppearance(named: .aqua)
        secondText.appearance = NSAppearance(named: .darkAqua)
        let light = try Theme(name: "Default (Light)", withExtension: "xccolortheme")
        let dark = try Theme(name: "Default (Dark)", withExtension: "xccolortheme")
        XCTAssertEqual(firstText.backgroundColor, light.backgroundColor)
        XCTAssertEqual(secondText.backgroundColor, dark.backgroundColor)
        XCTAssertEqual(firstText.insertionPointStyle, .system)
        XCTAssertEqual(secondText.insertionPointStyle, .system)

        // Switching appearance must reload the palette even though the family
        // remains Default. Switch both ways to catch stale theme caches.
        firstText.appearance = NSAppearance(named: .darkAqua)
        secondText.appearance = NSAppearance(named: .aqua)
        XCTAssertEqual(firstText.backgroundColor, dark.backgroundColor)
        XCTAssertEqual(secondText.backgroundColor, light.backgroundColor)

        defaults.editorFontFamily = "Menlo"
        defaults.editorFontSize = 17.5
        defaults.insertionPointStyle = .watt
        firstText.appearance = nil
        secondText.appearance = nil
        defaults.appearanceMode = .dark
        NSApp.appearance = defaults.appearanceMode.appearance
        await Task.yield()
        for textView in [firstText, secondText] {
            XCTAssertEqual(textView.font.familyName, "Menlo")
            XCTAssertEqual(textView.font.pointSize, 17.5)
            XCTAssertEqual(textView.backgroundColor, dark.backgroundColor)
            XCTAssertEqual(textView.insertionPointStyle, .watt)
        }
        XCTAssertTrue(firstText.buffer === secondText.buffer)
        XCTAssertFalse(document.isDocumentEdited)
        let third = document.makeDocumentViewController()
        let thirdText = try XCTUnwrap((third.view as? NSScrollView)?.documentView as? TextView)
        XCTAssertEqual(thirdText.font.familyName, "Menlo")
        XCTAssertEqual(thirdText.font.pointSize, 17.5)
        XCTAssertEqual(thirdText.backgroundColor, dark.backgroundColor)
        XCTAssertEqual(thirdText.insertionPointStyle, .watt)
        views.addArrangedSubview(third.view)
        defaults.insertionPointStyle = .system
        defaults.appearanceMode = .light
        NSApp.appearance = defaults.appearanceMode.appearance
        await Task.yield()
        XCTAssertEqual(firstText.backgroundColor, light.backgroundColor)
        XCTAssertEqual(secondText.backgroundColor, light.backgroundColor)
        XCTAssertEqual(thirdText.backgroundColor, light.backgroundColor)
        for textView in [firstText, secondText, thirdText] {
            XCTAssertEqual(textView.insertionPointStyle, .system)
        }
        XCTAssertEqual(defaults.editorTheme, .default)
        XCTAssertFalse(document.isDocumentEdited)
        defaults.appearanceMode = .system
        NSApp.appearance = defaults.appearanceMode.appearance
        XCTAssertNil(NSApp.appearance)
    }

    func testDetachingDuringLiveScrollBalancesTextInputNotifications() throws {
        let scroll = TextView.scrollableTextView()
        let view = try XCTUnwrap(scroll.documentView as? TextView)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        XCTAssertEqual(view.textInputGeometryChangeDepth, 1)
        scroll.documentView = nil
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        scroll.documentView = view
        XCTAssertEqual(view.textInputGeometryChangeDepth, 0)
    }

    func testOffscreenCaretStaysHiddenWhenWindowBecomesKey() throws {
        // Parallel test hosts cannot all own the key window. Drive the same
        // notifications with a deterministic key state.
        final class TestWindow: NSWindow {
            var key = true
            override var isKeyWindow: Bool { key }
        }
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = TextView.scrollableTextView()
        window.contentView = scroll
        let view = try XCTUnwrap(scroll.documentView as? TextView)
        view.buffer.replaceContents(with: Rope(String(repeating: "line\n", count: 100)), language: .plainText)
        window.orderFront(nil)
        XCTAssertTrue(window.makeFirstResponder(view))
        window.displayIfNeeded()
        XCTAssertTrue(view.visibleRect.intersects(view.systemInsertionIndicator.frame))
        XCTAssertNotEqual(view.systemInsertionIndicator.displayMode, .hidden)
        window.key = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        view.selection = Selection(caretAt: view.buffer.endIndex, affinity: .upstream, granularity: .character)
        window.displayIfNeeded()
        XCTAssertEqual(view.systemInsertionIndicator.displayMode, .hidden)
        window.key = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        window.displayIfNeeded()
        XCTAssertEqual(view.systemInsertionIndicator.displayMode, .hidden)
    }

    func testUnmarkingDoesNotStyleCommittedTextOrOtherPanes() throws {
        let view = TextView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let other = TextView(frame: view.frame)
        other.buffer = view.buffer
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: .notFound)
        XCTAssertNil(other.typingAttributes.underlineStyle)
        view.unmarkText()
        view.insertText("x", replacementRange: .notFound)
        let committed = try XCTUnwrap(view.attributedSubstring(forProposedRange: NSRange(location: 0, length: 2), actualRange: nil))
        XCTAssertEqual(committed.string, "かx")
        XCTAssertNil(committed.attribute(.underlineStyle, at: 0, effectiveRange: nil))
        XCTAssertNil(committed.attribute(.underlineStyle, at: 1, effectiveRange: nil))

        view.buffer.replaceContents(with: "", language: .c)
        view.setMarkedText("123", selectedRange: NSRange(location: 3, length: 0), replacementRange: .notFound)
        XCTAssertEqual(view.buffer.runs[view.buffer.startIndex].attributes.token?.type, .number)
        view.selectAll(nil)
        XCTAssertEqual(view.buffer.runs[view.buffer.startIndex].attributes.token?.type, .number)
    }

    func testCompositionUsesInsertionPointStyleWithoutStylingCommittedText() throws {
        let textView = TextView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        textView.buffer.replaceContents(with: "Original text", language: .plainText)
        textView.moveToEndOfDocument(nil)
        textView.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0), replacementRange: .notFound)
        var marked = try XCTUnwrap(textView.attributedSubstring(forProposedRange: textView.markedRange(), actualRange: nil))
        XCTAssertEqual(marked.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int, NSUnderlineStyle.thick.rawValue)
        XCTAssertEqual(marked.attribute(.underlineColor, at: 0, effectiveRange: nil) as? NSColor, .textInsertionPointColor)
        // Only the first run supplies an explicit input-method style.
        let supplied = NSMutableAttributedString(string: "かな")
        supplied.addAttributes([.underlineStyle: NSUnderlineStyle.double.rawValue, .underlineColor: NSColor.systemRed], range: NSRange(location: 0, length: 1))
        textView.setMarkedText(supplied, selectedRange: NSRange(location: 2, length: 0), replacementRange: .notFound)
        marked = try XCTUnwrap(textView.attributedSubstring(forProposedRange: textView.markedRange(), actualRange: nil))
        XCTAssertEqual(marked.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int, NSUnderlineStyle.double.rawValue)
        XCTAssertEqual(marked.attribute(.underlineColor, at: 0, effectiveRange: nil) as? NSColor, .systemRed)
        XCTAssertEqual(marked.attribute(.underlineStyle, at: 1, effectiveRange: nil) as? Int, NSUnderlineStyle.thick.rawValue)
        XCTAssertEqual(marked.attribute(.underlineColor, at: 1, effectiveRange: nil) as? NSColor, .textInsertionPointColor)

        textView.insertText("é", replacementRange: .notFound)
        textView.insertText("x", replacementRange: .notFound)
        let committedRange = NSRange(location: textView.selectedRange().location - 2, length: 2)
        let committed = try XCTUnwrap(textView.attributedSubstring(forProposedRange: committedRange, actualRange: nil))
        XCTAssertEqual(committed.string, "éx")
        XCTAssertNil(committed.attribute(.underlineStyle, at: 0, effectiveRange: nil))
        XCTAssertNil(committed.attribute(.underlineColor, at: 1, effectiveRange: nil))

        textView.insertionPointStyle = .watt
        textView.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: .notFound)
        marked = try XCTUnwrap(textView.attributedSubstring(forProposedRange: textView.markedRange(), actualRange: nil))
        XCTAssertEqual(marked.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? NSColor,
                       textView.theme.markedTextAttributes.backgroundColor)
        XCTAssertEqual(marked.attribute(.underlineColor, at: 0, effectiveRange: nil) as? NSColor,
                       textView.theme.markedTextAttributes.underlineColor)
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
                buffer.replaceContents(with: Rope("recovered \(index) β\n"), language: .plainText)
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
                buffer.replaceContents(with: Rope("recovered again \(index)\n"), language: .plainText)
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

    func testExternalChangesProtectEdits() async throws {
        let defaults = UserDefaults.standard
        let mode = defaults.autosaveMode
        defaults.autosaveMode = .manual
        defer { defaults.autosaveMode = mode }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        try "original".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try Document(contentsOf: url, ofType: "public.plain-text")
        let controller = EditorWindowController()
        document.addWindowController(controller)
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        defer { document.updateChangeCount(.changeCleared); document.close() }
        let buffer = try XCTUnwrap(textBuffer(of: document))
        buffer.replaceContents(with: "mine", language: .plainText)
        document.updateChangeCount(.changeDone)

        func waitUntil(_ condition: () -> Bool) async throws {
            for _ in 0..<300 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("Timed out waiting for the document to handle an external change")
        }

        func respond(_ response: NSApplication.ModalResponse) async throws {
            try await waitUntil { window.attachedSheet != nil }
            XCTAssertEqual(String(buffer.text), "mine")
            XCTAssertTrue(document.isDocumentEdited)
            window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: response)
            try await waitUntil { window.attachedSheet == nil }
        }

        for (text, response) in [("other", NSApplication.ModalResponse.alertFirstButtonReturn), ("newer", .alertSecondButtonReturn)] {
            try text.write(to: url, atomically: true, encoding: .utf8)
            document.presentedItemDidChange()
            try await respond(response)
        }
        try await waitUntil { !document.isDocumentEdited }
        XCTAssertEqual(String(buffer.text), "newer")
        try "clean reload".write(to: url, atomically: true, encoding: .utf8)
        document.presentedItemDidChange()
        try await waitUntil { String(buffer.text) == "clean reload" }
        XCTAssertFalse(document.isDocumentEdited)

        buffer.replaceContents(with: "mine", language: .plainText)
        document.updateChangeCount(.changeDone)
        var destination: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
        let trashed = try XCTUnwrap(destination as URL?)
        defer { try? FileManager.default.removeItem(at: trashed) }
        document.presentedItemDidMove(to: trashed)
        try await respond(.alertSecondButtonReturn)
        XCTAssertNil(document.fileURL)
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(document.isDocumentEdited)
    }

    func testFailedFirstRecoveryWriteClearsMissingURL() async throws {
        class FailingDocument: Document {
            override nonisolated func write(to url: URL, ofType typeName: String) throws {
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        let defaults = UserDefaults.standard
        let mode = defaults.autosaveMode
        defaults.autosaveMode = .recovery
        defer { defaults.autosaveMode = mode }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        try "original".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try FailingDocument(contentsOf: url, ofType: "public.plain-text")
        defer { document.updateChangeCount(.changeCleared); document.close() }
        document.updateChangeCount(.changeDone)
        do {
            try await document.autosave(withImplicitCancellability: false)
            XCTFail("Expected a failed write")
        } catch {
            XCTAssertNil(document.autosavedContentsFileURL)
            XCTAssertFalse(DocumentController.autosavedDocumentIDs.values.contains(document.editorRestorationID.uuidString))
            XCTAssertTrue(document.hasUnautosavedChanges)
        }
    }

    func testNamedRecoveryKeepsDifferentWindowContentsOnce() async throws {
        let controller = DocumentController.shared
        let existing = Set(controller.documents)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        let recovery = url.appendingPathExtension("recovery.txt")
        defer {
            for document in Set(controller.documents).subtracting(existing) {
                document.updateChangeCount(.changeCleared)
                document.close()
            }
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: recovery)
        }
        try "original".write(to: url, atomically: true, encoding: .utf8)
        try "autosave".write(to: recovery, atomically: true, encoding: .utf8)
        let original = try document("newer snapshot")
        original.fileURL = url
        original.updateChangeCount(.changeDone)
        let editor = EditorViewController()
        editor.open(original)
        let snapshot = editor.snapshot()
        original.updateChangeCount(.changeCleared)
        original.close()
        let recovered = try Document(for: url, withContentsOf: recovery, ofType: "public.plain-text")
        controller.addDocument(recovered)
        await editor.restore(snapshot)
        await editor.restore(snapshot)
        XCTAssertTrue(editor.focusedTab?.document === recovered)
        XCTAssertEqual(String(try XCTUnwrap(textBuffer(of: recovered)).text), "autosave")
        let copies = Set(controller.documents).subtracting(existing).subtracting([recovered])
        XCTAssertEqual(copies.count, 1)
        let copy = try XCTUnwrap(copies.first as? Document)
        XCTAssertTrue(copy.isDocumentEdited)
        XCTAssertNil(copy.fileURL)
        XCTAssertEqual(String(try XCTUnwrap(textBuffer(of: copy)).text), "newer snapshot")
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

    func testDiscardedNamedEditsRestoreOnlyDiskContents() async throws {
        let defaults = UserDefaults.standard
        let mode = defaults.autosaveMode
        let discarded = Document.discardedEditorRestorationIDs
        defaults.autosaveMode = .manual
        defer {
            defaults.autosaveMode = mode
            Document.discardedEditorRestorationIDs = discarded
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        try "disk".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let edited = try document("discarded")
        edited.fileURL = url
        edited.updateChangeCount(.changeDone)
        let editor = EditorViewController()
        editor.open(edited)
        let snapshot = editor.snapshot()
        edited.close()
        await editor.restore(snapshot)
        let restored = try XCTUnwrap(editor.focusedTab?.document)
        defer { restored.updateChangeCount(.changeCleared); restored.close() }
        XCTAssertEqual(restored.fileURL, url)
        XCTAssertFalse(restored.isDocumentEdited)
        XCTAssertEqual(String(try XCTUnwrap(textBuffer(of: restored)).text), "disk")
    }

    func testClosedUnsavedDraftDoesNotReturnFromPreCloseSnapshots() async throws {
        let defaults = UserDefaults.standard
        let keys = [UserDefaults.Keys.autosaveMode, "discardedEditorRestorationIDs"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        for mode: UserDefaults.AutosaveMode in [.manual, .recovery] {
            defaults.autosaveMode = mode
            let discarded = try document("Discard me")
            discarded.updateChangeCount(.changeDone)
            let kept = try document("Keep this")
            let first = EditorViewController(), second = EditorViewController()
            first.open(discarded)
            let left = first.focusedPane
            let right = first.split(left, edge: .right, animated: false)
            first.open(kept, in: right)
            first.focus(left)
            second.open(discarded)
            XCTAssertNil(discarded.autosavedContentsFileURL)
            let beforeClose = [first.snapshot(), second.snapshot()]
            discarded.close() // AppKit closes a still-edited draft after Delete.
            defer { kept.close() }

            for (index, snapshot) in beforeClose.enumerated() {
                let restored = EditorViewController()
                await restored.restore(snapshot)
                defer {
                    for document in Set(restored.tabs.map(\.document)) {
                        document.updateChangeCount(.changeCleared)
                        document.close()
                    }
                }
                XCTAssertEqual(restored.tabs.map(\.document.editorRestorationID), index == 0 ? [kept.editorRestorationID] : [], "\(mode)")
                if index == 0 {
                    XCTAssertEqual(restored.layout.paneIDs, [right.id])
                    let document = try XCTUnwrap(restored.focusedTab?.document)
                    XCTAssertEqual(String(try XCTUnwrap(textBuffer(of: document)).text), "Keep this")
                }
            }
        }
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
