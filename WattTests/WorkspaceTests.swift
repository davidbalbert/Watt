import XCTest
@testable import Watt

final class WorkspaceTests: XCTestCase {
    @MainActor
    func testDelayedInitialLoadAndExpansionKeepMainQueueFree() throws {
        // FSEvents reports /private/var, while standardizedFileURL uses /var for temporary files.
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let subdirectory = directory.appendingPathComponent("Folder", isDirectory: true)
        let nestedDirectory = subdirectory.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "hello".write(to: subdirectory.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try "nested".write(to: nestedDirectory.appendingPathComponent("inner.txt"), atomically: true, encoding: .utf8)

        let presenter = DocumentTests.SlowPresenter(url: directory)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        let workspace = try Workspace(url: directory)
        XCTAssertFalse(workspace.root.isLoaded)
        workspace.fileQueue.isSuspended = true
        defer { workspace.fileQueue.isSuspended = false }
        let browser = WorkspaceBrowserViewController(workspace: workspace)
        _ = browser.view
        let queued = expectation(for: NSPredicate { _, _ in workspace.fileQueue.operationCount > 0 }, evaluatedWith: nil)
        wait(for: [queued], timeout: 5)
        let heartbeat = expectation(description: "main queue runs while initial access waits")
        DispatchQueue.main.async { heartbeat.fulfill() }
        wait(for: [heartbeat], timeout: 1)
        XCTAssertEqual(browser.outlineView.numberOfRows, 0)

        workspace.fileQueue.isSuspended = false
        let loaded = expectation(for: NSPredicate { _, _ in browser.outlineView.numberOfRows == 1 }, evaluatedWith: nil)
        wait(for: [loaded], timeout: 5)
        XCTAssertEqual(presenter.mainThreadRanWhileReaderWaited.withLock { $0 }, true)
        let windowID = UUID().uuidString
        let autosaveName = "WorkspaceBrowserOutlineView \(windowID)"
        browser.outlineView.autosaveName = autosaveName
        defer { UserDefaults.standard.removeObject(forKey: "NSOutlineView Items \(autosaveName)") }
        let folder = try XCTUnwrap(workspace.children.first)
        workspace.fileQueue.isSuspended = true
        browser.outlineView.expandItem(folder.id)
        let expanding = expectation(for: NSPredicate { _, _ in workspace.fileQueue.operationCount > 0 }, evaluatedWith: nil)
        wait(for: [expanding], timeout: 5)
        XCTAssertTrue(browser.outlineView.isItemExpanded(folder.id))
        browser.outlineView.collapseItem(folder.id)
        workspace.fileQueue.isSuspended = false
        let childrenLoaded = expectation(for: NSPredicate { _, _ in workspace.children.first?.isLoaded == true }, evaluatedWith: nil)
        wait(for: [childrenLoaded], timeout: 5)
        XCTAssertFalse(browser.outlineView.isItemExpanded(folder.id))
        XCTAssertEqual(browser.outlineView.numberOfRows, 1)
        browser.outlineView.expandItem(folder.id)
        XCTAssertEqual(browser.outlineView.numberOfRows, 3)
        let nested = try XCTUnwrap(workspace.children.first?.children?.first { $0.isFolder })
        browser.outlineView.expandItem(nested.id)
        let nestedLoaded = expectation(for: NSPredicate { _, _ in browser.outlineView.numberOfRows == 4 }, evaluatedWith: nil)
        wait(for: [nestedLoaded], timeout: 5)

        try "new".write(to: subdirectory.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let refreshed = expectation(for: NSPredicate { _, _ in browser.outlineView.numberOfRows == 5 }, evaluatedWith: nil)
        wait(for: [refreshed], timeout: 10)
        XCTAssertEqual(workspace.children.first?.children?.map(\.nameWithExtension), ["file.txt", "Nested", "new.txt"])

        let reopened = WorkspaceBrowserViewController(workspace: try Workspace(url: directory))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = .init(windowID)
        window.contentViewController = reopened
        window.orderFront(nil)
        defer { window.close() }
        let restored = expectation(for: NSPredicate { _, _ in reopened.outlineView.numberOfRows == 5 }, evaluatedWith: nil)
        wait(for: [restored], timeout: 5)
        XCTAssertTrue(reopened.outlineView.isItemExpanded(folder.id))
        XCTAssertTrue(reopened.outlineView.isItemExpanded(nested.id))
    }

    @MainActor
    func testRemovedFolderDiscardsDelayedLoadAndErrorsCanRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let subdirectory = directory.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = try Workspace(url: directory)
        try await workspace.loadDirectory(url: directory)
        let folderID = try XCTUnwrap(workspace.children.first?.id)

        workspace.fileQueue.isSuspended = true
        let pending = Task { try await workspace.loadDirectory(url: subdirectory) }
        let queued = expectation(for: NSPredicate { _, _ in workspace.fileQueue.operationCount > 0 }, evaluatedWith: nil)
        let waitResult = await XCTWaiter.fulfillment(of: [queued], timeout: 5)
        XCTAssertEqual(waitResult, .completed)
        try FileManager.default.moveItem(at: subdirectory, to: directory.appendingPathComponent("Old", isDirectory: true))
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: false)
        var replacement = [try Dirent(for: subdirectory)]
        XCTAssertNotEqual(replacement.first?.id, folderID)
        try workspace.updateChildren(of: directory, to: &replacement)
        workspace.fileQueue.isSuspended = false
        let discarded = try await pending.value
        XCTAssertNil(discarded)
        XCTAssertFalse(try XCTUnwrap(workspace.children.first).isLoaded)

        try FileManager.default.removeItem(at: subdirectory)
        do {
            try await workspace.loadDirectory(url: subdirectory)
            XCTFail("A current folder's read error must reach the caller")
        } catch {
            XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
        }
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: false)
        try "retry".write(to: subdirectory.appendingPathComponent("retry.txt"), atomically: true, encoding: .utf8)
        let retried = try await workspace.loadDirectory(url: subdirectory)
        XCTAssertEqual(retried?.map(\.nameWithExtension), ["retry.txt"])
    }
}
