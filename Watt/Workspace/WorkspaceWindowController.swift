import Cocoa

class WorkspaceWindowController: EditorWindowController {
    static let didRestoreOpenDocument = Notification.Name("WorkspaceWindowController.didRestoreOpenDocument")

    // Keep the folder alive even while another document owns the window controller.
    let workspaceDocument: WorkspaceFolderDocument
    let workspace: Workspace
    var workspaceViewController: WorkspaceViewController!
    override var emptyDocument: NSDocument? { workspaceDocument }
    var documentPaneViewController: DocumentPaneViewController { editor.focusedPane }

    private let folderProxyView = FolderProxyView.make()
    private var folderURLObservation: NSKeyValueObservation?
    override var document: AnyObject? { didSet { updateFolderProxy() } }

    var selectedURLs: [URL] = [] {
        didSet {
            if selectedURLs.count == 1 {
                let url = selectedURLs[0]
                Task { await openDocument(url) }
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
            MainActor.assumeIsolated { self?.updateFolderProxy() }
        }
        updateFolderProxy()
    }

    private func updateFolderProxy() {
        guard isWindowLoaded, let window = window as? Window, let folderProxyView else { return }
        folderProxyView.url = workspaceDocument.fileURL
        window.titlePrefixView = document != nil && document !== workspaceDocument ? folderProxyView : nil
    }

    @discardableResult
    func openDocument(_ url: URL) async -> Bool { await editor.open(url) }
    func openDocument(_ document: Document) async -> Bool { editor.open(document); return true }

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
        } catch { presentError(error) }
    }

    override func encodeRestorableState(with coder: NSCoder) {
        super.encodeRestorableState(with: coder)
        coder.encode(workspaceDocument.fileURL, forKey: DocumentController.RestorationKeys.substituteDocumentURL)
    }

    override func windowWillClose(_ notification: Notification) {
        if let identifier = window?.identifier {
            UserDefaults.standard.removeObject(forKey: "NSOutlineView Items WorkspaceBrowserOutlineView \(identifier.rawValue)")
        }
        super.windowWillClose(notification)
        workspaceDocument.close()
    }
}
