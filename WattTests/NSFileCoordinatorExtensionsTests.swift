//
//  NSFileCoordinatorExtensionsTests.swift
//  WattTests
//

import XCTest
@testable import Watt

final class NSFileCoordinatorExtensionsTests: XCTestCase {
    final class SavingPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        var saveCount = 0

        init(url: URL) {
            self.presentedItemURL = url
        }

        func savePresentedItemChanges(completionHandler: @escaping (Error?) -> Void) {
            saveCount += 1
            completionHandler(nil)
        }
    }

    func testCoordinateReadingPassesOptions() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("hello".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let presenter = SavingPresenter(url: url)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        // Without options, other presenters are asked to save first.
        try NSFileCoordinator().coordinate(readingItemAt: url) { _ in }
        XCTAssertEqual(presenter.saveCount, 1)

        // .withoutChanges reads without asking them to save.
        try NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges) { _ in }
        XCTAssertEqual(presenter.saveCount, 1)
    }
}
