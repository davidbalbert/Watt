import AppKit
import XCTest
@testable import Watt

final class WorkspaceWindowControllerTests: XCTestCase {
    @MainActor
    private class CloseControlledDocument: Document {
        var closeRequested: XCTestExpectation?
        var closeReplies: [CheckedContinuation<Bool, Never>] = []

        override func canClose() async -> Bool {
            await withCheckedContinuation { continuation in
                closeReplies.append(continuation)
                closeRequested?.fulfill()
            }
        }

        override func makeDocumentViewController() -> DocumentViewController {
            let controller = DocumentViewController()
            controller.view = NSView()
            return controller
        }
    }

    @MainActor
    private func makeWindowController() throws -> (WorkspaceFolderDocument, WorkspaceWindowController) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        let folder = WorkspaceFolderDocument()
        folder.workspace = try Workspace(url: url)
        let controller = WorkspaceWindowController(workspaceDocument: folder)
        controller.workspaceViewController = WorkspaceViewController(workspace: folder.workspace)
        return (folder, controller)
    }

    @MainActor
    func testOverlappingOpensCompletingInOrder() async throws {
        try await checkOverlappingOpens(completeFirstRequestFirst: true)
    }

    @MainActor
    func testOverlappingOpensCompletingInReverseOrder() async throws {
        try await checkOverlappingOpens(completeFirstRequestFirst: false)
    }

    @MainActor
    private func checkOverlappingOpens(completeFirstRequestFirst: Bool) async throws {
        let (folder, controller) = try makeWindowController()
        defer { folder.removeWindowController(controller) }
        let original = CloseControlledDocument()
        let first = CloseControlledDocument()
        let second = CloseControlledDocument()
        let openedOriginal = await controller.openDocument(original)
        XCTAssertTrue(openedOriginal)

        let firstCloseRequested = expectation(description: "First open awaits close permission")
        original.closeRequested = firstCloseRequested
        let firstOpen = Task { await controller.openDocument(first) }
        await fulfillment(of: [firstCloseRequested], timeout: 5)

        let secondCloseRequested = expectation(description: "Second open awaits close permission")
        original.closeRequested = secondCloseRequested
        let secondOpen = Task { await controller.openDocument(second) }
        await fulfillment(of: [secondCloseRequested], timeout: 5)

        let winner = completeFirstRequestFirst ? first : second
        let loser = completeFirstRequestFirst ? second : first
        let winningOpen = completeFirstRequestFirst ? firstOpen : secondOpen
        let staleOpen = completeFirstRequestFirst ? secondOpen : firstOpen
        original.closeReplies[completeFirstRequestFirst ? 0 : 1].resume(returning: true)
        let didOpenWinner = await winningOpen.value
        XCTAssertTrue(didOpenWinner)
        let winningController = try XCTUnwrap(controller.focusedDocumentViewController)
        XCTAssertTrue(winningController.document === winner)

        original.closeReplies[completeFirstRequestFirst ? 1 : 0].resume(returning: true)
        let didOpenStaleRequest = await staleOpen.value
        XCTAssertFalse(didOpenStaleRequest)
        XCTAssertTrue(controller.focusedDocumentViewController === winningController)
        XCTAssertTrue(controller.documentPaneViewController.document === winner)
        XCTAssertTrue(controller.document === winner)
        XCTAssertEqual(winner.documentViewControllers, [winningController])
        XCTAssertTrue(loser.documentViewControllers.isEmpty)
        XCTAssertTrue(original.documentViewControllers.isEmpty)
        winner.removeDocumentViewController(winningController)
        winner.removeWindowController(controller)
    }

    @MainActor
    func testCancelledCloseKeepsOriginalDocument() async throws {
        let (folder, controller) = try makeWindowController()
        defer { folder.removeWindowController(controller) }
        let original = CloseControlledDocument()
        let replacement = CloseControlledDocument()
        _ = await controller.openDocument(original)
        let originalController = try XCTUnwrap(controller.focusedDocumentViewController)

        let closeRequested = expectation(description: "Open awaits close permission")
        original.closeRequested = closeRequested
        let open = Task { await controller.openDocument(replacement) }
        await fulfillment(of: [closeRequested], timeout: 5)
        original.closeReplies[0].resume(returning: false)
        let didOpen = await open.value

        XCTAssertFalse(didOpen)
        XCTAssertTrue(controller.focusedDocumentViewController === originalController)
        XCTAssertTrue(controller.document === original)
        XCTAssertEqual(original.documentViewControllers, [originalController])
        XCTAssertTrue(replacement.documentViewControllers.isEmpty)
        original.removeDocumentViewController(originalController)
        original.removeWindowController(controller)
    }
}
