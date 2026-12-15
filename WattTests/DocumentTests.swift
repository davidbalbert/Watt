//
//  DocumentTests.swift
//  WattTests
//

import XCTest
import UniformTypeIdentifiers
import os
@testable import Watt

final class DocumentTests: XCTestCase {
    @MainActor
    func testTypingAfterRevertUpdatesSelectionsInAllWindows() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        try "original contents before reverting".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let type = UTType.plainText.identifier
        let doc = try Document(contentsOf: url, ofType: type)
        defer { doc.close() }
        guard case let .text(buffer) = doc.storage else { return XCTFail("expected text") }

        let views = (0..<2).map { _ in
            let view = TextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
            view.buffer = buffer
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            doc.addWindowController(NSWindowController(window: window))
            return view
        }
        for view in views {
            view.selection = Selection(caretAt: buffer.endIndex, affinity: .upstream, granularity: .character)
        }
        try "restored text".write(to: url, atomically: true, encoding: .utf8)
        try doc.revert(toContentsOf: url, ofType: type)
        for view in views {
            XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 0))
        }

        views[0].insertText("🐢", replacementRange: NSRange(location: NSNotFound, length: 0))
        for view in views {
            view.layout()
            XCTAssertEqual(view.selectedRange(), NSRange(location: 2, length: 0))
        }
        views[1].insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        for view in views {
            view.layout()
            XCTAssertEqual(view.selectedRange(), NSRange(location: 3, length: 0))
        }
        XCTAssertEqual(String(buffer.text), "🐢!restored text")

        views[0].insertText("replacement", replacementRange: NSRange(location: 0, length: buffer.utf16.count))
        for view in views {
            XCTAssertEqual(view.selectedRange(), NSRange(location: 11, length: 0))
            XCTAssertNotNil(view.layoutManager.caretRect(for: view.selection.head, affinity: view.selection.affinity))
        }
    }

    @MainActor
    func testCustomErrorSheetWaitsForActivitiesAndHoldsActivityUntilDismissed() throws {
        let doc = try Document(type: UTType.plainText.identifier)
        defer { doc.close() }
        let controller = NSViewController()
        controller.view = NSView()
        let window = NSWindow(contentViewController: controller)
        doc.addWindowController(NSWindowController(window: window))

        var finishPreviousActivity: (() -> Void)!
        let previousActivity = expectation(description: "previous activity started")
        doc.performActivity(withSynchronousWaiting: false) {
            finishPreviousActivity = $0
            previousActivity.fulfill()
        }
        wait(for: [previousActivity], timeout: 5)
        controller.enqueueErrorPresentation(NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError))

        var nextActivityRan = false
        let nextActivity = expectation(description: "next activity")
        doc.performActivity(withSynchronousWaiting: false) { done in
            nextActivityRan = true
            done()
            nextActivity.fulfill()
        }

        XCTAssertNil(window.attachedSheet)
        finishPreviousActivity()
        let presented = expectation(for: NSPredicate { _, _ in window.attachedSheet != nil }, evaluatedWith: nil)
        wait(for: [presented], timeout: 5)
        XCTAssertFalse(nextActivityRan)
        let sheet = try XCTUnwrap(window.attachedSheet)
        window.endSheet(sheet, returnCode: .OK)
        wait(for: [nextActivity], timeout: 5)
    }

    // AppKit only waits synchronously for these activities with in-place autosaving.
    // Other test processes can change the shared saving preference mid-test.
    class InPlaceDocument: Document {
        override class var autosavesInPlace: Bool { true }
    }

    class FailingReloadDocument: InPlaceDocument {
        override func revert(toContentsOf url: URL, ofType typeName: String) throws {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError)
        }
    }

    @MainActor
    func testReloadErrorSheetAllowsFileAccessButBlocksOtherActivitiesUntilDismissed() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        try "external contents".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let doc = try FailingReloadDocument(type: UTType.plainText.identifier)
        defer { doc.close() }
        doc.fileURL = url
        let oldDate = Date(timeIntervalSince1970: 1)
        doc.fileModificationDate = oldDate
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        doc.addWindowController(NSWindowController(window: window))

        doc.presentedItemDidChange()
        let presented = expectation(for: NSPredicate { _, _ in window.attachedSheet != nil }, evaluatedWith: nil)
        wait(for: [presented], timeout: 5)
        XCTAssertEqual(doc.fileModificationDate, oldDate)

        var nextActivityRan = false
        let nextActivity = expectation(description: "next activity")
        doc.performActivity(withSynchronousWaiting: false) { done in
            nextActivityRan = true
            done()
            nextActivity.fulfill()
        }
        let fileAccess = expectation(description: "file access released while sheet is open")
        doc.performAsynchronousFileAccess { done in
            done()
            fileAccess.fulfill()
        }
        let coordinated = expectation(description: "coordinated read released while sheet is open")
        DispatchQueue.global().async {
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { _ in
                coordinated.fulfill()
            }
            XCTAssertNil(error)
        }
        wait(for: [fileAccess, coordinated], timeout: 5)
        XCTAssertFalse(nextActivityRan)
        let sheet = try XCTUnwrap(window.attachedSheet)
        window.endSheet(sheet, returnCode: .OK)
        wait(for: [nextActivity], timeout: 5)
    }

    // Pauses the first async save after it unblocks the main thread, so a test can
    // edit the document while the save writes.
    class PausingDocument: InPlaceDocument {

        nonisolated let unblocked = XCTestExpectation(description: "unblocked user interaction")
        nonisolated let resume = DispatchSemaphore(value: 0)
        nonisolated let shouldPause = OSAllocatedUnfairLock(initialState: true)

        override nonisolated func unblockUserInteraction() {
            super.unblockUserInteraction()

            let pause = !Thread.isMainThread && shouldPause.withLock { pause in
                defer { pause = false }
                return pause
            }

            if pause {
                unblocked.fulfill()
                _ = resume.wait(timeout: .now() + 10)
            }
        }
    }

    class FailingFirstSaveDocument: PausingDocument {
        override nonisolated func write(to url: URL, ofType typeName: String) throws {
            if shouldPause.withLock({ $0 }) {
                unblockUserInteraction()
                throw CocoaError(.fileWriteUnknown)
            }
            try super.write(to: url, ofType: typeName)
        }

        override func willPresentError(_ error: Error) -> Error {
            XCTAssertNil(windowForSheet?.attachedSheet, "Delete must wait for the save error")
            return super.willPresentError(error)
        }
    }

    @MainActor
    func testWorkspaceDeleteWaitsForFailedSaveAndAllowsRetry() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "file.txt")
        try "original".write(to: url, atomically: true, encoding: .utf8)
        let doc = try FailingFirstSaveDocument(contentsOf: url, ofType: UTType.plainText.identifier)
        defer { doc.close() }
        let browser = WorkspaceBrowserViewController(workspace: try Workspace(url: directory))
        let window = NSWindow(contentViewController: browser)
        window.identifier = .init(UUID().uuidString)
        doc.addWindowController(NSWindowController(window: window))
        browser.outlineView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        guard case let .text(buffer) = doc.storage else {
            return XCTFail("expected a text document")
        }
        buffer.replaceSubrange(buffer.documentRange, with: "edited")
        doc.updateChangeCount(.changeDone)

        // Use the Save action so AppKit presents the write error itself. If Delete
        // gets there first, AppKit can lose the error and never finish the save.
        doc.save(nil)
        wait(for: [doc.unblocked], timeout: 5)
        browser.delete(self)
        // Let the browser's main-actor task request the sheet before the write fails.
        Task { @MainActor in doc.resume.signal() }

        let failed = expectation(for: NSPredicate { _, _ in window.attachedSheet != nil }, evaluatedWith: nil)
        wait(for: [failed], timeout: 5)
        let errorSheet = try XCTUnwrap(window.attachedSheet)
        window.endSheet(errorSheet, returnCode: .OK)
        let confirmation = expectation(for: NSPredicate { _, _ in
            window.attachedSheet != nil && window.attachedSheet !== errorSheet
        }, evaluatedWith: nil)
        wait(for: [confirmation], timeout: 5)
        let deleteSheet = try XCTUnwrap(window.attachedSheet)
        window.endSheet(deleteSheet, returnCode: .alertSecondButtonReturn)

        let ready = expectation(description: "both activities finished")
        doc.performActivity(withSynchronousWaiting: false) { done in
            done()
            ready.fulfill()
        }
        guard XCTWaiter().wait(for: [ready], timeout: 5) == .completed else {
            return XCTFail("a subsequent save would block")
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "original")
        doc.save(nil)
        let saved = expectation(for: NSPredicate { _, _ in !doc.isDocumentEdited }, evaluatedWith: nil)
        wait(for: [saved], timeout: 5)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "edited")
    }

    private class NonInPlaceDocument: PausingDocument {
        override class var autosavesInPlace: Bool { false }
    }

    func testEditsMadeDuringAsynchronousSaveAreNotSaved() throws {
        try checkAsynchronousSave(PausingDocument(type: UTType.plainText.identifier))
    }

    func testEditsDuringNonInPlaceSaveRemainUnsaved() throws {
        try checkAsynchronousSave(NonInPlaceDocument(type: UTType.plainText.identifier))
    }

    func testEditsDuringRecoveryAutosaveStillNeedAutosaving() throws {
        try checkAsynchronousSave(NonInPlaceDocument(type: UTType.plainText.identifier), operation: .autosaveElsewhereOperation)
    }

    private func checkAsynchronousSave(_ doc: PausingDocument, operation: NSDocument.SaveOperationType = .saveOperation) throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: url) }

        let type = UTType.plainText.identifier
        defer { doc.close() }

        guard case let .text(buffer) = doc.storage else {
            XCTFail("expected a text document")
            return
        }

        let before = String(repeating: "before\n", count: 10_000)
        buffer.replaceSubrange(buffer.documentRange, with: before)
        doc.updateChangeCount(.changeDone)

        let saved = expectation(description: "saved")
        doc.save(to: url, ofType: type, for: operation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }

        // save(to:ofType:for:completionHandler:) starts the save on a later turn of the run loop,
        // so run the run loop until the background write unblocks the main thread.
        XCTAssertEqual(XCTWaiter().wait(for: [doc.unblocked], timeout: 10), .completed, "save didn't write asynchronously")

        // Type into the middle of the document once before the save continues, and once
        // while it writes in the background.
        func insert(_ s: String, at offset: Int) {
            let i = buffer.index(at: offset)
            buffer.replaceSubrange(i..<i, with: s)
            doc.updateChangeCount(.changeDone)
        }
        insert("x", at: 1000)
        doc.resume.signal()
        insert("y", at: 50_000)

        var after = before
        after.insert("x", at: after.index(after.startIndex, offsetBy: 1000))
        after.insert("y", at: after.index(after.startIndex, offsetBy: 50_000))

        wait(for: [saved], timeout: 10)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), before)
        XCTAssertTrue(doc.isDocumentEdited)
        XCTAssertTrue(doc.hasUnautosavedChanges)

        // AppKit removes the recovery file after the explicit save.
        let destination = operation == .autosaveElsewhereOperation ? url.appendingPathExtension("saved.txt") : url
        defer { try? FileManager.default.removeItem(at: destination) }
        let savedAgain = expectation(description: "saved again")
        doc.save(to: destination, ofType: type, for: .saveOperation) { error in
            XCTAssertNil(error)
            savedAgain.fulfill()
        }
        wait(for: [savedAgain], timeout: 10)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), after)
        XCTAssertFalse(doc.isDocumentEdited)
    }

    // Delay the reload until the main queue signals the semaphore or two seconds pass.
    // If the main thread is waiting for reader(nil), it can't send the signal in time.
    final class SlowPresenter: NSObject, NSFilePresenter {
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        let mainThreadRanWhileReaderWaited = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        var whileReaderWaits: () -> Void = {}

        init(url: URL) {
            presentedItemURL = url
        }

        func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
            whileReaderWaits()
            let ran = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { ran.signal() }
            let result = ran.wait(timeout: .now() + 2) == .success
            mainThreadRanWhileReaderWaited.withLock { $0 = result }
            reader(nil)
        }
    }

    @MainActor
    func testReloadingExternalChangesDoesNotBlockMainThread() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        try "theirs".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let doc = try Document(type: UTType.plainText.identifier)
        doc.fileURL = url
        doc.fileModificationDate = Date(timeIntervalSince1970: 1)
        defer { doc.close() }

        guard case let .text(buffer) = doc.storage else {
            XCTFail("expected a text document")
            return
        }

        let other = SlowPresenter(url: url)
        NSFileCoordinator.addFilePresenter(other)
        defer { NSFileCoordinator.removeFilePresenter(other) }

        doc.presentedItemDidChange()
        let reloaded = expectation(for: NSPredicate { _, _ in String(buffer.text) == "theirs" }, evaluatedWith: nil)
        wait(for: [reloaded], timeout: 10)
        XCTAssertEqual(other.mainThreadRanWhileReaderWaited.withLock { $0 }, true)
    }

    @MainActor
    func testFailedReloadWhileSaveWaitsDoesNotDeadlock() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        try "external contents".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let doc = try FailingReloadDocument(type: UTType.plainText.identifier)
        defer { doc.close() }
        doc.fileURL = url
        doc.fileModificationDate = Date(timeIntervalSince1970: 1)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        doc.addWindowController(NSWindowController(window: window))

        // While the reload waits for a reader, start an activity that waits synchronously, like
        // a save. The reload fails, and its error sheet must not keep the save from running.
        let other = SlowPresenter(url: url)
        let activityRan = expectation(description: "synchronous activity ran")
        other.whileReaderWaits = {
            DispatchQueue.main.async {
                doc.performActivity(withSynchronousWaiting: true) { done in
                    XCTAssertNil(window.attachedSheet)
                    done()
                    activityRan.fulfill()
                }
            }
        }
        NSFileCoordinator.addFilePresenter(other)
        defer { NSFileCoordinator.removeFilePresenter(other) }

        doc.presentedItemDidChange()
        wait(for: [activityRan], timeout: 5)
        XCTAssertEqual(other.mainThreadRanWhileReaderWaited.withLock { $0 }, false)
        let shown = expectation(for: NSPredicate { _, _ in window.attachedSheet != nil }, evaluatedWith: nil)
        wait(for: [shown], timeout: 5)
        window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .OK)
    }

    @MainActor
    func testSavingWhileReloadWaitsDoesNotDeadlock() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        try "theirs".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let doc = try InPlaceDocument(type: UTType.plainText.identifier)
        doc.fileURL = url
        doc.fileModificationDate = Date(timeIntervalSince1970: 1)
        defer { doc.close() }

        guard case let .text(buffer) = doc.storage else {
            XCTFail("expected a text document")
            return
        }

        // While the reload waits for a reader, start an activity on the main thread that waits
        // synchronously, like a save does. It blocks the main thread until the reload ends.
        let other = SlowPresenter(url: url)
        let activityRan = expectation(description: "synchronous activity ran")
        other.whileReaderWaits = {
            DispatchQueue.main.async {
                doc.performActivity(withSynchronousWaiting: true) { done in
                    activityRan.fulfill()
                    done()
                }
            }
        }
        NSFileCoordinator.addFilePresenter(other)
        defer { NSFileCoordinator.removeFilePresenter(other) }

        doc.presentedItemDidChange()
        wait(for: [activityRan], timeout: 10)
        XCTAssertEqual(other.mainThreadRanWhileReaderWaited.withLock { $0 }, false)
        XCTAssertEqual(String(buffer.text), "theirs")
    }
}
