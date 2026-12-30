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
        XCTAssertEqual(browser.outlineView.numberOfRows, 0)
        let queued = expectation(for: NSPredicate { _, _ in workspace.fileQueue.operationCount > 0 }, evaluatedWith: nil)
        wait(for: [queued], timeout: 5)
        let heartbeat = expectation(description: "main queue runs while initial access waits")
        DispatchQueue.main.async { heartbeat.fulfill() }
        wait(for: [heartbeat], timeout: 1)
        let rootLoading = expectation(for: NSPredicate { _, _ in browser.outlineView.numberOfRows == 1 }, evaluatedWith: nil)
        wait(for: [rootLoading], timeout: 5)
        let rootCell = try XCTUnwrap(browser.outlineView.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSStackView)
        XCTAssertEqual((rootCell.views.last as? NSTextField)?.stringValue, "Loading…")
        XCTAssertTrue(rootCell.views.first is NSProgressIndicator)
        let rootLoadingItem = try XCTUnwrap(browser.outlineView.item(atRow: 0))
        XCTAssertEqual(browser.outlineView.delegate?.outlineView?(browser.outlineView, shouldSelectItem: rootLoadingItem), false)
        XCTAssertNil(browser.outlineView.dataSource?.outlineView?(browser.outlineView, pasteboardWriterForItem: rootLoadingItem))

        workspace.fileQueue.isSuspended = false
        let loaded = expectation(for: NSPredicate { _, _ in workspace.root.isLoaded && browser.outlineView.numberOfRows == 1 }, evaluatedWith: nil)
        wait(for: [loaded], timeout: 5)
        XCTAssertEqual(presenter.mainThreadRanWhileReaderWaited.withLock { $0 }, true)
        let windowID = UUID().uuidString
        let autosaveName = "WorkspaceBrowserOutlineView \(windowID)"
        browser.outlineView.autosaveName = autosaveName
        defer { UserDefaults.standard.removeObject(forKey: "NSOutlineView Items \(autosaveName)") }
        let folder = try XCTUnwrap(workspace.children.first)
        let folderItem = try XCTUnwrap(browser.outlineView.item(atRow: 0))
        workspace.fileQueue.isSuspended = true
        browser.outlineView.expandItem(folderItem)
        XCTAssertEqual(browser.outlineView.numberOfRows, 1)
        let expanding = expectation(for: NSPredicate { _, _ in browser.outlineView.numberOfRows == 2 }, evaluatedWith: nil)
        wait(for: [expanding], timeout: 5)
        let childCell = try XCTUnwrap(browser.outlineView.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NSStackView)
        XCTAssertEqual((childCell.views.last as? NSTextField)?.stringValue, "Loading…")
        XCTAssertTrue(browser.outlineView.isItemExpanded(folderItem))
        browser.outlineView.collapseItem(folderItem)
        XCTAssertEqual(browser.outlineView.numberOfRows, 1)
        workspace.fileQueue.isSuspended = false
        let childrenLoaded = expectation(for: NSPredicate { _, _ in workspace.children.first?.isLoaded == true }, evaluatedWith: nil)
        wait(for: [childrenLoaded], timeout: 5)
        XCTAssertFalse(browser.outlineView.isItemExpanded(folderItem))
        XCTAssertEqual(browser.outlineView.numberOfRows, 1)
        browser.outlineView.expandItem(folderItem)
        XCTAssertEqual(browser.outlineView.numberOfRows, 3)
        let nested = try XCTUnwrap(workspace.children.first?.children?.first { $0.isFolder })
        let nestedItem = try XCTUnwrap(browser.outlineView.item(atRow: 2))
        browser.outlineView.expandItem(nestedItem)
        let nestedLoaded = expectation(for: NSPredicate { _, _ in browser.outlineView.numberOfRows == 4 }, evaluatedWith: nil)
        wait(for: [nestedLoaded], timeout: 5)

        workspace.fileQueue.isSuspended = true
        try "new".write(to: subdirectory.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let refreshing = expectation(for: NSPredicate { _, _ in workspace.fileQueue.operationCount > 0 }, evaluatedWith: nil)
        wait(for: [refreshing], timeout: 5)
        XCTAssertEqual(browser.outlineView.numberOfRows, 4)
        // A loaded folder keeps its rows, even if the refresh outlasts the indicator delay.
        let refreshWait = expectation(description: "refresh remains delayed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { refreshWait.fulfill() }
        wait(for: [refreshWait], timeout: 1)
        XCTAssertEqual(browser.outlineView.numberOfRows, 4)
        workspace.fileQueue.isSuspended = false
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
        XCTAssertTrue(reopened.outlineView.isItemExpanded(folderItem))
        XCTAssertTrue(reopened.outlineView.isItemExpanded(nestedItem))
        // Existing saved Dirent payloads must still decode after adding browser-only rows.
        let savedFolder = try PropertyListEncoder().encode(folder)
        let savedNested = try PropertyListEncoder().encode(nested)
        XCTAssertEqual(reopened.outlineView.dataSource?.outlineView?(reopened.outlineView, itemForPersistentObject: savedFolder) as? WorkspaceBrowserViewController.Item.ID, folderItem as? WorkspaceBrowserViewController.Item.ID)
        XCTAssertEqual(reopened.outlineView.dataSource?.outlineView?(reopened.outlineView, itemForPersistentObject: savedNested) as? WorkspaceBrowserViewController.Item.ID, nestedItem as? WorkspaceBrowserViewController.Item.ID)
    }

    @MainActor
    func testFailedRootLoadRemovesLoadingIndicator() throws {
        class Browser: WorkspaceBrowserViewController {
            var presentedError: Error?

            override func presentError(_ error: Error) -> Bool {
                presentedError = error
                return false
            }
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = try Workspace(url: directory)
        workspace.fileQueue.isSuspended = true
        defer { workspace.fileQueue.isSuspended = false }
        let browser = Browser(workspace: workspace)
        _ = browser.view
        let loading = expectation(for: NSPredicate { _, _ in browser.outlineView.numberOfRows == 1 }, evaluatedWith: nil)
        wait(for: [loading], timeout: 5)

        try FileManager.default.removeItem(at: directory)
        workspace.fileQueue.isSuspended = false
        let failed = expectation(for: NSPredicate { _, _ in browser.presentedError != nil }, evaluatedWith: nil)
        wait(for: [failed], timeout: 5)
        XCTAssertFalse(workspace.root.isLoaded)
        XCTAssertEqual(browser.outlineView.numberOfRows, 0)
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
