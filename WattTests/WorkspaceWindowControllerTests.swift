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
        folder.addWindowController(controller)
        controller.loadWindowIfNeeded()
        defer { controller.window?.close() }
        let document = try Document(type: "public.plain-text")
        let fileURL = folderURL.appendingPathComponent("Selected.txt")
        document.fileURL = fileURL

        for hasOpenDocument in [false, true] {
            if hasOpenDocument { controller.editor.open(document) }
            let coder = NSKeyedArchiver(requiringSecureCoding: true)
            controller.encodeRestorableState(with: coder)
            coder.finishEncoding()
            let state = try NSKeyedUnarchiver(forReadingFrom: coder.encodedData)
            defer { state.finishDecoding() }

            XCTAssertEqual(state.decodeObject(of: NSURL.self, forKey: DocumentController.RestorationKeys.substituteDocumentURL) as? URL, folderURL)
            let data = try XCTUnwrap(state.decodeObject(of: NSData.self, forKey: "editorLayout") as Data?)
            let snapshot = try JSONDecoder().decode(EditorViewController.Snapshot.self, from: data)
            XCTAssertEqual(snapshot.documents.map(\.url), hasOpenDocument ? [fileURL] : [])
            XCTAssertEqual(snapshot.panes.first?.selected, controller.editor.focusedTab?.id)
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
        let document = try Document(type: "public.plain-text")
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
