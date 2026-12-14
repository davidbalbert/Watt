//
//  DocumentTests.swift
//  WattTests
//

@preconcurrency import Foundation
import XCTest
import UniformTypeIdentifiers
import os
@testable import Watt

final class DocumentTests: XCTestCase {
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

        let savedAgain = expectation(description: "saved again")
        doc.save(to: url, ofType: type, for: .saveOperation) { error in
            XCTAssertNil(error)
            savedAgain.fulfill()
        }
        wait(for: [savedAgain], timeout: 10)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), after)
        XCTAssertFalse(doc.isDocumentEdited)
    }

    // Another app with the same file open that makes readers wait. While it holds a
    // reader, it checks whether the main thread can run.
    final class SlowPresenter: NSObject, NSFilePresenter {
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        let mainThreadRanWhileReaderWaited = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        var whileReaderWaits: () -> Void = {}

        init(url: URL) {
            presentedItemURL = url
        }

        func relinquishPresentedItem(toReader reader: @escaping ((() -> Void)?) -> Void) {
            whileReaderWaits()
            let ran = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { ran.signal() }
            let result = ran.wait(timeout: .now() + 2) == .success
            mainThreadRanWhileReaderWaited.withLock { $0 = result }
            reader(nil)
        }
    }

    func testReloadingExternalChangesDoesNotBlockMainThread() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: url) }

        let type = UTType.plainText.identifier
        let doc = try Document(type: type)
        // A document presents its file only when it is in a document controller.
        NSDocumentController.shared.addDocument(doc)
        defer { doc.close() }

        guard case let .text(buffer) = doc.storage else {
            XCTFail("expected a text document")
            return
        }

        buffer.replaceSubrange(buffer.documentRange, with: "ours")
        let saved = expectation(description: "saved")
        doc.save(to: url, ofType: type, for: .saveOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        wait(for: [saved], timeout: 10)

        let other = SlowPresenter(url: url)
        NSFileCoordinator.addFilePresenter(other)
        defer { NSFileCoordinator.removeFilePresenter(other) }

        changeFileUntilReloadWaits(for: other, buffer: buffer)
        XCTAssertEqual(other.mainThreadRanWhileReaderWaited.withLock { $0 }, true)
    }

    func testSavingWhileReloadWaitsDoesNotDeadlock() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: url) }

        let type = UTType.plainText.identifier
        let doc = try Document(type: type)
        NSDocumentController.shared.addDocument(doc)
        defer { doc.close() }

        guard case let .text(buffer) = doc.storage else {
            XCTFail("expected a text document")
            return
        }

        buffer.replaceSubrange(buffer.documentRange, with: "ours")
        let saved = expectation(description: "saved")
        doc.save(to: url, ofType: type, for: .saveOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        wait(for: [saved], timeout: 10)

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

        changeFileUntilReloadWaits(for: other, buffer: buffer)
        wait(for: [activityRan], timeout: 10)
    }

    @MainActor
    func testExternalChangePreservesEditsAndUndoHistory() throws {
        // Cover both an already-edited document and typing while coordination waits.
        for editWhileWaiting in [false, true] {
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
            defer { try? FileManager.default.removeItem(at: url) }

            let type = UTType.plainText.identifier
            let doc = try Document(type: type)
            defer { doc.close() }
            guard case let .text(buffer) = doc.storage else {
                XCTFail("expected a text document")
                return
            }

            buffer.replaceSubrange(buffer.documentRange, with: "original")
            let saved = expectation(description: "saved")
            doc.save(to: url, ofType: type, for: .saveOperation) { error in
                XCTAssertNil(error)
                saved.fulfill()
            }
            wait(for: [saved], timeout: 10)

            // Leave the document out of the controller so only our explicit notification
            // below starts a reload, and automatic presenter saves cannot hide the conflict.
            var edited = false
            func edit() {
                let undo = doc.undoManager!
                undo.beginUndoGrouping()
                buffer.replaceSubrange(buffer.documentRange, with: "unsaved ours")
                undo.registerUndo(withTarget: buffer) { target in
                    target.replaceSubrange(target.documentRange, with: "original")
                }
                undo.endUndoGrouping()
                doc.updateChangeCount(.changeDone)
                edited = true
                XCTAssertTrue(doc.hasUnautosavedChanges)
            }
            if !editWhileWaiting { edit() }
            let modificationDate = doc.fileModificationDate

            let other = SlowPresenter(url: url)
            let finished = expectation(description: "reload activity finished")
            other.whileReaderWaits = {
                DispatchQueue.main.async {
                    if !edited { edit() }
                    // This activity runs only after the reload releases its activity.
                    doc.performActivity(withSynchronousWaiting: false) { done in
                        done()
                        finished.fulfill()
                    }
                }
            }
            NSFileCoordinator.addFilePresenter(other)
            defer { NSFileCoordinator.removeFilePresenter(other) }

            try "theirs".write(to: url, atomically: true, encoding: .utf8)
            doc.presentedItemDidChange()
            wait(for: [finished], timeout: 10)

            XCTAssertEqual(other.mainThreadRanWhileReaderWaited.withLock { $0 }, true)
            XCTAssertEqual(String(buffer.text), "unsaved ours")
            XCTAssertTrue(doc.hasUnautosavedChanges)
            XCTAssertEqual(doc.fileModificationDate, modificationDate)
            XCTAssertTrue(doc.undoManager!.canUndo)

            // The unchanged modification date must leave AppKit's conflict detection intact.
            let conflicted = expectation(description: "save detects external change")
            doc.save(to: url, ofType: type, for: .saveOperation) { error in
                let error = error as NSError?
                XCTAssertEqual(error?.domain, NSCocoaErrorDomain)
                XCTAssertNotNil(error?.userInfo[NSRecoveryAttempterErrorKey])
                XCTAssertFalse(error?.localizedRecoveryOptions?.isEmpty ?? true)
                conflicted.fulfill()
            }
            wait(for: [conflicted], timeout: 10)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "theirs")
            let undo = doc.undoManager!
            // Avoid scheduling AppKit's undo-triggered autosaving safety UI after this
            // headless document closes and the temporary file is removed.
            doc.undoManager = nil
            undo.undo()
            XCTAssertEqual(String(buffer.text), "original")
        }
    }

    // Another process changes the file. File coordination doesn't always ask other to
    // relinquish for the reload's read, so change the file until it does.
    func changeFileUntilReloadWaits(for other: SlowPresenter, buffer: Buffer) {
        for i in 1...5 {
            let text = "theirs \(i)"
            DispatchQueue.global().async {
                var error: NSError?
                NSFileCoordinator().coordinate(writingItemAt: other.presentedItemURL!, options: [], error: &error) { url in
                    try! text.write(to: url, atomically: true, encoding: .utf8)
                }
            }

            let reloaded = expectation(for: NSPredicate { _, _ in String(buffer.text) == text }, evaluatedWith: nil)
            wait(for: [reloaded], timeout: 10)
            if other.mainThreadRanWhileReaderWaited.withLock({ $0 }) != nil {
                return
            }
        }
        XCTFail("the reload never waited for other")
    }
}
