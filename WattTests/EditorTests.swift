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
