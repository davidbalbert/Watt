//
//  DocumentTests.swift
//  WattTests
//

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
