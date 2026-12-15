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
        override class var autosavesInPlace: Bool { true }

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
}
