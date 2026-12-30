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
        controller.presentErrorAsSheet(NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError))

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

    class FailingReloadDocument: Document {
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
    class PausingDocument: Document {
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
        let loaded = expectation(for: NSPredicate { _, _ in browser.outlineView.numberOfRows == 1 }, evaluatedWith: nil)
        wait(for: [loaded], timeout: 5)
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

    func testEditsMadeDuringAsynchronousSaveAreNotSaved() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: url) }

        let type = UTType.plainText.identifier
        let doc = try PausingDocument(type: type)
        defer { doc.close() }

        guard case let .text(buffer) = doc.storage else {
            XCTFail("expected a text document")
            return
        }

        let before = String(repeating: "before\n", count: 10_000)
        buffer.replaceSubrange(buffer.documentRange, with: before)
        doc.updateChangeCount(.changeDone)

        let saved = expectation(description: "saved")
        doc.save(to: url, ofType: type, for: .saveOperation) { error in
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
        XCTAssertTrue(doc.hasChangesSinceExplicitSave)

        let savedAgain = expectation(description: "saved again")
        doc.save(to: url, ofType: type, for: .saveOperation) { error in
            XCTAssertNil(error)
            savedAgain.fulfill()
        }
        wait(for: [savedAgain], timeout: 10)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), after)
        XCTAssertFalse(doc.isDocumentEdited)
        XCTAssertFalse(doc.hasChangesSinceExplicitSave)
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

        func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
            relinquishPresentedItem(toReader: writer)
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

        let doc = try Document(type: UTType.plainText.identifier)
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
        let requestedActivity = OSAllocatedUnfairLock(initialState: false)
        other.whileReaderWaits = {
            guard requestedActivity.withLock({ requested in
                if requested { return false }
                requested = true
                return true
            }) else { return }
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

    @MainActor
    func testMetadataOnlyExternalChangeRefreshesDocumentName() throws {
        var url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        try "original".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let doc = try Document(contentsOf: url, ofType: UTType.plainText.identifier)
        defer { doc.close() }
        let date = doc.fileModificationDate
        XCTAssertEqual(doc.displayName, url.lastPathComponent)

        var values = URLResourceValues()
        values.hasHiddenExtension = true
        try url.setResourceValues(values)
        doc.presentedItemDidChange()
        let refreshed = expectation(for: NSPredicate { _, _ in
            doc.displayName == url.deletingPathExtension().lastPathComponent
        }, evaluatedWith: nil)
        wait(for: [refreshed], timeout: 5)
        XCTAssertEqual(doc.fileModificationDate, date)
        XCTAssertFalse(doc.hasUnautosavedChanges)
    }

    class CountingReloadDocument: Document {
        nonisolated let reads = OSAllocatedUnfairLock(initialState: 0)

        override nonisolated func read(from url: URL, ofType typeName: String) throws {
            reads.withLock { $0 += 1 }
            try super.read(from: url, ofType: typeName)
        }
    }

    @MainActor
    func testExternalChangeNoticeWaitsForPendingSynchronousSave() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        try "theirs".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let doc = try Document(type: UTType.plainText.identifier)
        doc.fileURL = url
        doc.fileModificationDate = Date(timeIntervalSince1970: 1)
        NSDocumentController.shared.addDocument(doc)
        defer { doc.close() }
        guard case let .text(buffer) = doc.storage else { return XCTFail("expected text") }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        doc.addWindowController(NSWindowController(window: window))
        buffer.replaceSubrange(buffer.documentRange, with: "ours")
        doc.updateChangeCount(.changeDone)

        let other = SlowPresenter(url: url)
        let requestedSave = OSAllocatedUnfairLock(initialState: false)
        let saved = expectation(description: "waiting synchronous save completed before notice")
        other.whileReaderWaits = {
            guard requestedSave.withLock({ requested in
                if requested { return false }
                requested = true
                return true
            }) else { return }
            DispatchQueue.main.async {
                doc.performActivity(withSynchronousWaiting: true) { done in
                    XCTAssertNil(window.attachedSheet)
                    XCTAssertEqual(String(buffer.text), "theirs")
                    done()
                    saved.fulfill()
                }
            }
        }
        NSFileCoordinator.addFilePresenter(other)
        defer { NSFileCoordinator.removeFilePresenter(other) }

        // One notification avoids a second reload activity masking the ordering bug.
        doc.presentedItemDidChange()
        wait(for: [saved], timeout: 20)
        XCTAssertEqual(other.mainThreadRanWhileReaderWaited.withLock { $0 }, false)
        let presented = expectation(for: NSPredicate { _, _ in window.attachedSheet != nil }, evaluatedWith: nil)
        wait(for: [presented], timeout: 10)
        window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .alertFirstButtonReturn)
    }

    @MainActor
    func testExternalChangesPreserveBothTextsAndRestoreDurably() throws {
        let type = UTType.plainText.identifier
        for coordinated in [false, true] {
            for state in ["unsaved", "autosaved", "saved"] {
                let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
                defer { try? FileManager.default.removeItem(at: url) }
                try "original".write(to: url, atomically: true, encoding: .utf8)
                let doc = try CountingReloadDocument(contentsOf: url, ofType: type)
                NSDocumentController.shared.addDocument(doc)
                defer { doc.close() }
                guard case let .text(buffer) = doc.storage else { return XCTFail("expected text") }
                let first = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
                let front = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
                doc.addWindowController(NSWindowController(window: first))
                doc.addWindowController(NSWindowController(window: front))
                front.makeKeyAndOrderFront(nil)
                XCTAssertTrue(doc.windowForSheet === front)
                doc.undoManager!.groupsByEvent = false
                buffer.replaceSubrange(buffer.documentRange, with: "ours 🐢")
                doc.updateChangeCount(.changeDone)
                if state != "unsaved" {
                    let saved = expectation(description: "initial \(state)")
                    doc.save(to: url, ofType: type, for: state == "autosaved" ? .autosaveInPlaceOperation : .saveOperation) { error in
                        XCTAssertNil(error)
                        saved.fulfill()
                    }
                    wait(for: [saved], timeout: 10)
                    XCTAssertFalse(doc.hasUnautosavedChanges)
                }
                XCTAssertEqual(doc.hasChangesSinceExplicitSave, state != "saved")

                let written = expectation(description: "external writer")
                DispatchQueue.global().async {
                    if coordinated {
                        var error: NSError?
                        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { actualURL in
                            // The backup must exist BEFORE a coordinated writer runs,
                            // including when autosave made both public dirty flags false.
                            let versions = NSFileVersion.otherVersionsOfItem(at: actualURL) ?? []
                            XCTAssertTrue(versions.contains { (try? String(contentsOf: $0.url, encoding: .utf8)) == "ours 🐢" })
                            try! "theirs, longer".write(to: actualURL, atomically: true, encoding: .utf8)
                        }
                        XCTAssertNil(error)
                    } else {
                        try! "theirs, longer".write(to: url, atomically: true, encoding: .utf8)
                        doc.presentedItemDidChange()
                    }
                    written.fulfill()
                }
                let reloaded = expectation(for: NSPredicate { _, _ in String(buffer.text) == "theirs, longer" }, evaluatedWith: nil)
                wait(for: [written, reloaded], timeout: 15)
                XCTAssertEqual(doc.reads.withLock { $0 }, 2)
                XCTAssertFalse(doc.hasChangesSinceExplicitSave)
                XCTAssertFalse(doc.hasUnautosavedChanges)
                let versions = NSFileVersion.otherVersionsOfItem(at: url) ?? []
                for text in ["ours 🐢", "theirs, longer"] {
                    XCTAssertTrue(versions.contains {
                        !$0.isDiscardable && (try? String(contentsOf: $0.url, encoding: .utf8)) == text
                    }, "\(coordinated) \(state) missing durable \(text)")
                }

                if state != "saved" {
                    let presented = expectation(for: NSPredicate { _, _ in front.attachedSheet != nil }, evaluatedWith: nil)
                    wait(for: [presented], timeout: 5)
                    XCTAssertNil(first.attachedSheet)
                    let accessed = expectation(description: "file access during notice")
                    doc.performAsynchronousFileAccess { done in done(); accessed.fulfill() }
                    wait(for: [accessed], timeout: 5)
                    var activityFinished = false
                    let finished = expectation(description: "notice activity finished")
                    doc.performActivity(withSynchronousWaiting: false) { done in
                        activityFinished = true
                        done()
                        finished.fulfill()
                    }
                    XCTAssertFalse(activityFinished)
                    front.endSheet(try XCTUnwrap(front.attachedSheet), returnCode: .alertSecondButtonReturn)
                    wait(for: [finished], timeout: 5)
                    XCTAssertEqual(String(buffer.text), "ours 🐢")
                    let restored = expectation(for: NSPredicate { _, _ in doc.hasChangesSinceExplicitSave }, evaluatedWith: nil)
                    wait(for: [restored], timeout: 5)
                    XCTAssertTrue(doc.isDocumentEdited)
                    XCTAssertTrue(doc.hasChangesSinceExplicitSave)
                    doc.undoManager!.undo()
                    XCTAssertEqual(String(buffer.text), "theirs, longer")
                    XCTAssertFalse(doc.hasChangesSinceExplicitSave)
                    doc.undoManager!.redo()
                    XCTAssertEqual(String(buffer.text), "ours 🐢")
                    let redone = expectation(for: NSPredicate { _, _ in doc.hasChangesSinceExplicitSave }, evaluatedWith: nil)
                    wait(for: [redone], timeout: 5)
                    XCTAssertTrue(doc.hasChangesSinceExplicitSave)
                    let saved = expectation(description: "save restored text")
                    doc.save(to: url, ofType: type, for: .saveOperation) { error in
                        XCTAssertNil(error)
                        saved.fulfill()
                    }
                    wait(for: [saved], timeout: 10)
                    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "ours 🐢")
                } else {
                    let finished = expectation(description: "silent reload finished")
                    doc.performActivity(withSynchronousWaiting: false) { done in done(); finished.fulfill() }
                    wait(for: [finished], timeout: 5)
                    XCTAssertNil(front.attachedSheet)
                }
                // Duplicate notifications must not reread or show another notice.
                doc.presentedItemDidChange()
                let duplicate = expectation(description: "duplicate notification finished")
                DispatchQueue.main.async {
                    doc.performActivity(withSynchronousWaiting: false) { done in done(); duplicate.fulfill() }
                }
                wait(for: [duplicate], timeout: 5)
                XCTAssertEqual(doc.reads.withLock { $0 }, 2)
                XCTAssertNil(front.attachedSheet)
                doc.close()
                let reopened = try Document(contentsOf: url, ofType: type)
                defer { reopened.close() }
                XCTAssertFalse(reopened.hasChangesSinceExplicitSave)
                let retained = NSFileVersion.otherVersionsOfItem(at: url) ?? []
                XCTAssertTrue(retained.contains { (try? String(contentsOf: $0.url, encoding: .utf8)) == "theirs, longer" })
            }
        }
    }

    class FailingVersionDocument: Document {
        var failingText = "ours"
        var versionError: Error = CocoaError(.fileWriteOutOfSpace)

        override func preserveVersion(of text: Rope, at url: URL) throws {
            if String(text) == failingText { throw versionError }
            try super.preserveVersion(of: text, at: url)
        }
    }

    @MainActor
    func testBackupFailureOnlyShowsSystemDetailsForCocoaDiskFull() throws {
        func labels(in view: NSView) -> [String] {
            let own = (view as? NSTextField).map { [$0.stringValue] } ?? []
            return own + view.subviews.flatMap { labels(in: $0) }
        }

        for local in [true, false] {
            for (domain, code, showsDetails) in [
                (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError, true),
                (NSCocoaErrorDomain, NSFileWriteUnknownError, false),
                ("OtherDomain", NSFileWriteOutOfSpaceError, false)
            ] {
                let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
                try "original".write(to: url, atomically: true, encoding: .utf8)
                defer { try? FileManager.default.removeItem(at: url) }
                let doc = try FailingVersionDocument(contentsOf: url, ofType: UTType.plainText.identifier)
                NSDocumentController.shared.addDocument(doc)
                defer { doc.close() }
                doc.failingText = local ? "ours" : "theirs"
                doc.versionError = NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: "SYSTEM DETAIL"])
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
                doc.addWindowController(NSWindowController(window: window))
                guard case let .text(buffer) = doc.storage else { return XCTFail("expected text") }
                buffer.replaceSubrange(buffer.documentRange, with: "ours")
                doc.updateChangeCount(.changeDone)
                try "theirs".write(to: url, atomically: true, encoding: .utf8)
                doc.presentedItemDidChange()
                let presented = expectation(for: NSPredicate { _, _ in window.attachedSheet != nil }, evaluatedWith: nil)
                wait(for: [presented], timeout: 10)
                let sheet = try XCTUnwrap(window.attachedSheet)
                let text = labels(in: try XCTUnwrap(sheet.contentView)).joined(separator: "\n")
                XCTAssertTrue(text.contains(local ? "Your changes couldn’t be backed up to disk." : "The other application’s changes couldn’t be backed up to disk."))
                XCTAssertEqual(text.contains("\n\nSYSTEM DETAIL"), showsDetails)
                XCTAssertEqual(text.contains("SYSTEM DETAIL"), showsDetails)
                XCTAssertEqual(text.contains("You can still restore your changes now."), local)
                window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
                let finished = expectation(description: "backup failure dismissed")
                doc.performActivity(withSynchronousWaiting: false) { done in done(); finished.fulfill() }
                wait(for: [finished], timeout: 5)
            }
        }
    }

    @MainActor
    func testFailedBackupStillReloadsAndAllowsRestore() throws {
        for (restore, coordinated, saved) in [
            (false, false, false), (true, false, false),
            (false, true, false), (true, true, false),
            (false, false, true), (false, true, true)
        ] {
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
            try "original".write(to: url, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: url) }
            let doc = try FailingVersionDocument(contentsOf: url, ofType: UTType.plainText.identifier)
            NSDocumentController.shared.addDocument(doc)
            defer { doc.close() }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            doc.addWindowController(NSWindowController(window: window))
            doc.undoManager!.groupsByEvent = false
            guard case let .text(buffer) = doc.storage else { return XCTFail("expected text") }
            buffer.replaceSubrange(buffer.documentRange, with: "ours")
            doc.updateChangeCount(.changeDone)
            if saved {
                let saved = expectation(description: "explicit save before failed backup")
                doc.save(to: url, ofType: UTType.plainText.identifier, for: .saveOperation) { error in
                    XCTAssertNil(error)
                    saved.fulfill()
                }
                wait(for: [saved], timeout: 10)
            }
            let written = expectation(description: "writer proceeds after failed backup")
            DispatchQueue.global().async {
                if coordinated {
                    var error: NSError?
                    NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { actualURL in
                        try! "theirs".write(to: actualURL, atomically: true, encoding: .utf8)
                    }
                    XCTAssertNil(error)
                } else {
                    try! "theirs".write(to: url, atomically: true, encoding: .utf8)
                    doc.presentedItemDidChange()
                }
                written.fulfill()
            }
            let reloaded = expectation(for: NSPredicate { _, _ in String(buffer.text) == "theirs" }, evaluatedWith: nil)
            wait(for: [written, reloaded], timeout: 10)
            XCTAssertEqual(String(buffer.text), "theirs")
            XCTAssertFalse(doc.hasChangesSinceExplicitSave)
            if !saved {
                let presented = expectation(for: NSPredicate { _, _ in window.attachedSheet != nil }, evaluatedWith: nil)
                wait(for: [presented], timeout: 5)
                window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: restore ? .alertSecondButtonReturn : .alertFirstButtonReturn)
            }
            let finished = expectation(description: "failed backup notice finished")
            doc.performActivity(withSynchronousWaiting: false) { done in done(); finished.fulfill() }
            wait(for: [finished], timeout: 5)
            XCTAssertNil(window.attachedSheet)
            XCTAssertEqual(String(buffer.text), restore ? "ours" : "theirs")
            XCTAssertEqual(doc.hasChangesSinceExplicitSave, restore)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "theirs")
        }
    }

    @MainActor
    func testExplicitSaveBaselineTracksUndoRedoAutosaveAndSaveAs() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        let copy = url.appendingPathExtension("copy")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: copy) }
        let doc = try Document(type: UTType.plainText.identifier)
        defer { doc.close() }
        func save(_ operation: NSDocument.SaveOperationType, to url: URL) {
            let saved = expectation(description: "save \(operation)")
            doc.save(to: url, ofType: UTType.plainText.identifier, for: operation) { error in
                XCTAssertNil(error)
                saved.fulfill()
            }
            wait(for: [saved], timeout: 10)
        }
        doc.updateChangeCount(.changeDone)
        save(.saveOperation, to: url)
        XCTAssertFalse(doc.hasChangesSinceExplicitSave)
        doc.updateChangeCount(.changeDone)
        save(.autosaveInPlaceOperation, to: url)
        XCTAssertTrue(doc.hasChangesSinceExplicitSave)
        XCTAssertFalse(doc.isDocumentEdited)
        doc.updateChangeCount(.changeUndone)
        XCTAssertFalse(doc.hasChangesSinceExplicitSave)
        doc.updateChangeCount(.changeRedone)
        XCTAssertTrue(doc.hasChangesSinceExplicitSave)
        save(.saveAsOperation, to: copy)
        XCTAssertFalse(doc.hasChangesSinceExplicitSave)
        doc.updateChangeCount(.changeUndone)
        XCTAssertTrue(doc.hasChangesSinceExplicitSave)
        doc.updateChangeCount(.changeRedone)
        XCTAssertFalse(doc.hasChangesSinceExplicitSave)
        // A fresh edit after undoing past Save is NOT a redo to the saved baseline.
        doc.updateChangeCount(.changeUndone)
        doc.updateChangeCount(.changeDone)
        XCTAssertTrue(doc.hasChangesSinceExplicitSave)
        doc.updateChangeCount(.changeCleared)
        XCTAssertFalse(doc.hasChangesSinceExplicitSave)
    }
}
