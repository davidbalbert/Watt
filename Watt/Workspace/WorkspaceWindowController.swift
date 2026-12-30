import Cocoa

class WorkspaceWindowController: EditorWindowController {
    static let didRestoreOpenDocument = Notification.Name("WorkspaceWindowController.didRestoreOpenDocument")

    // Keep the folder alive even while another document owns the window controller.
    let workspaceDocument: WorkspaceFolderDocument
    let workspace: Workspace
    var workspaceViewController: WorkspaceViewController!
    override var emptyDocument: NSDocument? { workspaceDocument }

    // While a file is open, the system title shows the file, and this shows the
    // workspace folder in front of it.
    private var folderProxyView: FolderProxyView?
    private var folderURLObservation: NSKeyValueObservation?
    override var document: AnyObject? { didSet { updateFolderProxy() } }

    var selectedURLs: [URL] = [] {
        didSet {
            if selectedURLs.count == 1 {
                let url = selectedURLs[0]
                Task { await editor.open(url) }
            }
        }
    }

    init(workspaceDocument: WorkspaceFolderDocument) {
        self.workspaceDocument = workspaceDocument
        workspace = workspaceDocument.workspace
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadWindow() {
        workspaceViewController = WorkspaceViewController(workspace: workspace, editor: editor)
        window = Window(contentViewController: workspaceViewController)
        cascade()
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        window?.identifier = NSUserInterfaceItemIdentifier("WorkspaceWindow \(UUID())")
        folderURLObservation = workspaceDocument.observe(\.fileURL) { [weak self] _, _ in
            // KVO runs synchronously on the setter's thread. NSDocument marshals
            // its fileURL changes, including file-presenter moves, to the main thread.
            MainActor.assumeIsolated {
                self?.updateFolderProxy()
            }
        }
        updateFolderProxy()
    }

    private func updateFolderProxy() {
        // Reading window can load it, so check isWindowLoaded first.
        guard isWindowLoaded, let window = window as? Window else {
            return
        }

        guard let folderURL = workspaceDocument.fileURL,
              document != nil, document !== workspaceDocument else {
            window.titlePrefixView = nil
            return
        }

        if let folderProxyView {
            folderProxyView.url = folderURL
        } else {
            folderProxyView = FolderProxyView(url: folderURL)
        }
        window.titlePrefixView = folderProxyView
    }

    func revealInSidebar(_ url: URL) {
        let browser = workspaceViewController.browserViewController
        workspaceViewController.splitViewItems[0].isCollapsed = false
        do {
            var parent = url.deletingLastPathComponent()
            var ancestors: [URL] = []
            while workspace.isInWorkspace(parent) {
                ancestors.insert(parent, at: 0)
                parent.deleteLastPathComponent()
            }
            for ancestor in ancestors {
                try workspace.loadDirectory(url: ancestor)
                browser.updateView()
                if let id = try? Dirent(for: ancestor).id { browser.outlineView.expandItem(id) }
            }
            if let id = try? Dirent(for: url).id {
                let row = browser.outlineView.row(forItem: id)
                if row >= 0 {
                    browser.outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    browser.outlineView.scrollRowToVisible(row)
                }
            }
        } catch { workspaceViewController.enqueueErrorPresentation(error) }
    }

    override func encodeRestorableState(with coder: NSCoder) {
        super.encodeRestorableState(with: coder)
        coder.encode(workspaceDocument.synchronousFileURL, forKey: DocumentController.RestorationKeys.substituteDocumentURL)
    }

    override func windowWillClose(_ notification: Notification) {
        if let identifier = window?.identifier {
            UserDefaults.standard.removeObject(forKey: "NSOutlineView Items WorkspaceBrowserOutlineView \(identifier.rawValue)")
        }
        super.windowWillClose(notification)
        workspaceDocument.close()
    }
}
