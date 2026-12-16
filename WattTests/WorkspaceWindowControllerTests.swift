import XCTest
@testable import Watt

final class WorkspaceWindowControllerTests: XCTestCase {
    @MainActor
    func testRestorationEncodesWorkspaceAndOpenDocumentURLs() throws {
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

        let encoder = NSKeyedArchiver(requiringSecureCoding: true)
        controller.encodeRestorableState(with: encoder)
        let decoder = try NSKeyedUnarchiver(forReadingFrom: encoder.encodedData)
        XCTAssertEqual(decoder.decodeObject(of: NSURL.self, forKey: DocumentController.RestorationKeys.substituteDocumentURL) as? URL, folderURL)
        XCTAssertEqual(decoder.decodeObject(of: NSURL.self, forKey: WorkspaceWindowController.RestorationKeys.openDocumentURL) as? URL, document.fileURL)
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
