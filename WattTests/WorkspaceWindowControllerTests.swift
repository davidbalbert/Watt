import XCTest
@testable import Watt

final class WorkspaceWindowControllerTests: XCTestCase {
    @MainActor
    func testRestorableStatePreservesWorkspaceAndSelectedFileURLs() throws {
        let folderURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folderURL) }
        let folder = WorkspaceFolderDocument()
        folder.workspace = try Workspace(url: folderURL)
        folder.fileURL = folderURL
        let controller = WorkspaceWindowController(workspaceDocument: folder)
        let document = NSDocument()
        let fileURL = folderURL.appendingPathComponent("Selected.txt")
        document.fileURL = fileURL
        controller._selectedURLs = [fileURL]

        for currentDocument in [document, folder] {
            controller.document = currentDocument
            let coder = NSKeyedArchiver(requiringSecureCoding: true)
            controller.encodeRestorableState(with: coder)
            coder.finishEncoding()
            let state = try NSKeyedUnarchiver(forReadingFrom: coder.encodedData)
            defer { state.finishDecoding() }

            XCTAssertEqual(state.decodeObject(of: NSURL.self, forKey: DocumentController.RestorationKeys.substituteDocumentURL) as? URL, folderURL)
            XCTAssertEqual(state.decodeArrayOfObjects(ofClass: NSURL.self, forKey: WorkspaceWindowController.RestorationKeys.selectedURLs) as? [URL], [fileURL])
            let hasOpenDocument = state.containsValue(forKey: WorkspaceWindowController.RestorationKeys.openDocumentURL)
            XCTAssertEqual(hasOpenDocument, currentDocument === document)
            if hasOpenDocument {
                XCTAssertEqual(state.decodeObject(of: NSURL.self, forKey: WorkspaceWindowController.RestorationKeys.openDocumentURL) as? URL, fileURL)
            }
        }
    }

    @MainActor
    func testFolderPrefixRequiresFolderURL() throws {
        let folderURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folderURL) }

        let folder = WorkspaceFolderDocument()
        folder.workspace = try Workspace(url: folderURL)
        folder.fileURL = folderURL
        let controller = WorkspaceWindowController(workspaceDocument: folder)
        let document = NSDocument()
        document.fileURL = folderURL.appendingPathComponent("Document.swift")
        controller.document = document
        XCTAssertFalse(controller.isWindowLoaded)

        let window = try XCTUnwrap(controller.window as? Window)
        defer { window.close() }
        let loaded = expectation(for: NSPredicate { _, _ in folder.workspace.root.isLoaded }, evaluatedWith: nil)
        wait(for: [loaded], timeout: 5)
        XCTAssertNotNil(window.titlePrefixView)

        folder.fileURL = nil
        XCTAssertNil(window.titlePrefixView)

        folder.fileURL = folderURL
        XCTAssertNotNil(window.titlePrefixView)

        controller.document = folder
        XCTAssertNil(window.titlePrefixView)
    }

    @MainActor
    func testTitlePrefixFollowsDocumentProxy() throws {
        let window = Window(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let prefix = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 18))
        let frame = try XCTUnwrap(window.contentView?.superview)
        let fileURL = URL(fileURLWithPath: "/tmp/Document.swift")
        window.representedURL = fileURL
        window.titlePrefixView = prefix
        frame.layoutSubtreeIfNeeded()
        XCTAssertNotNil(prefix.superview)

        window.representedURL = nil
        frame.needsLayout = true
        frame.layoutSubtreeIfNeeded()
        XCTAssertNil(prefix.superview)

        window.representedURL = fileURL
        frame.needsLayout = true
        frame.layoutSubtreeIfNeeded()
        XCTAssertNotNil(prefix.superview)
    }
}
