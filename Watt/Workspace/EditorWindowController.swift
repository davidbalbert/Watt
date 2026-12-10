import Cocoa

// Shared by single-file and folder windows. The active NSDocument owns this window
// controller; background documents stay alive through their document views and tabs.
class EditorWindowController: WindowController, NSWindowDelegate, NSUserInterfaceValidations {
    let editor = EditorViewController()
    var emptyDocument: NSDocument? { nil }
    var documentViewControllers: [DocumentViewController] { editor.tabs.map(\.controller) }
    var focusedDocumentViewController: DocumentViewController? { editor.focusedTab?.controller }
    private var checkingClose = false

    init() { super.init(window: nil) }
    required init?(coder: NSCoder) { super.init(coder: coder) }
    override var windowNibName: NSNib.Name? { "" }

    override func loadWindow() {
        window = Window(contentViewController: editor)
        window?.contentMinSize = NSSize(width: 300, height: 300)
        cascade()
    }

    // Force AppKit's lazy window loading, including windowDidLoad().
    func loadWindowIfNeeded() { _ = window }

    override func windowDidLoad() {
        super.windowDidLoad()
        window?.delegate = self
        window?.tabbingMode = .disallowed
        window?.identifier = NSUserInterfaceItemIdentifier("EditorWindow \(UUID())")
        window?.titlebarSeparatorStyle = .line
        if editor.tabs.isEmpty, let document = document as? Document { editor.open(document) }
        synchronizeDocument()
    }

    func synchronizeDocument() {
        guard let next = editor.focusedTab?.document as NSDocument? ?? emptyDocument else { return }
        if document !== next {
            (document as? NSDocument)?.removeWindowController(self)
            next.addWindowController(self)
        }
        synchronizeWindowTitleWithDocumentName()
    }

    @IBAction func closeWindow(_ sender: Any?) { window?.performClose(sender) }

    @IBAction func closeTab(_ sender: Any?) {
        guard let tab = editor.focusedTab else { closeWindow(sender); return }
        Task { await editor.close(tab) }
    }

    @IBAction func newTab(_ sender: Any?) {
        do {
            let document = try DocumentController.shared.makeUntitledDocument(ofType: "public.plain-text") as! Document
            DocumentController.shared.addDocument(document)
            editor.open(document)
        } catch { presentError(error) }
    }

    @IBAction func duplicateTab(_ sender: Any?) {
        if let document = editor.focusedTab?.document { editor.open(document, duplicate: true) }
    }

    @IBAction func selectNextTab(_ sender: Any?) { selectTab(offset: 1) }
    @IBAction func selectPreviousTab(_ sender: Any?) { selectTab(offset: -1) }

    private func selectTab(offset: Int) {
        let pane = editor.focusedPane
        guard let tab = pane.selectedTab, let index = pane.tabs.firstIndex(where: { $0 === tab }) else { return }
        pane.select(pane.tabs[(index + offset + pane.tabs.count) % pane.tabs.count])
    }

    override func encodeRestorableState(with coder: NSCoder) {
        super.encodeRestorableState(with: coder)
        if let data = try? JSONEncoder().encode(editor.snapshot()) { coder.encode(data, forKey: "editorLayout") }
    }

    override func restoreState(with coder: NSCoder) {
        super.restoreState(with: coder)
        guard let data = coder.decodeObject(of: NSData.self, forKey: "editorLayout") as Data?,
              let snapshot = try? JSONDecoder().decode(EditorViewController.Snapshot.self, from: data) else { return }
        Task {
            await editor.restore(snapshot)
            NotificationCenter.default.post(name: WorkspaceWindowController.didRestoreOpenDocument, object: self)
        }
    }

    @IBAction func selectTabByNumber(_ sender: NSMenuItem) {
        let tabs = editor.focusedPane.tabs
        let index = sender.tag - 1
        if tabs.indices.contains(index) { editor.focusedPane.select(tabs[index]) }
    }

    @IBAction func splitRight(_ sender: Any?) { editor.split(editor.focusedPane, edge: .right) }
    @IBAction func splitDown(_ sender: Any?) { editor.split(editor.focusedPane, edge: .down) }
    @IBAction func focusSplit(_ sender: NSMenuItem) {
        if let direction = EditorViewController.Edge(rawValue: sender.tag) { editor.focus(direction: direction) }
    }
    @IBAction func closeSplit(_ sender: Any?) {
        let tabs = editor.focusedPane.tabs
        Task { for tab in tabs { if await !editor.close(tab) { break } } }
    }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)):
            return editor.focusedPane.tabs.count > 1
        case #selector(selectTabByNumber(_:)):
            let number = (item as? NSMenuItem)?.tag ?? 0
            return number > 0 && number <= editor.focusedPane.tabs.count
        case #selector(splitRight(_:)), #selector(splitDown(_:)), #selector(duplicateTab(_:)):
            return editor.focusedTab != nil
        case #selector(focusSplit(_:)), #selector(closeSplit(_:)):
            return editor.panes.count > 1
        default: return true
        }
    }

    func shouldClose(delegate: Any?, selector: Selector?, context: UnsafeMutableRawPointer?) {
        guard !checkingClose else { return }
        checkingClose = true
        let owner = document as? NSDocument
        Task {
            let original = editor.focusedTab
            var checked: Set<ObjectIdentifier> = []
            var allowed = true
            for tab in editor.tabs {
                let document = tab.document
                guard checked.insert(ObjectIdentifier(document)).inserted else { continue }
                if document.documentViewControllers.contains(where: { $0.editor !== editor }) { continue }
                editor.pane(containing: tab)?.select(tab)
                if await !document.canClose() { allowed = false; break }
            }
            if let original, let pane = editor.pane(containing: original) { pane.select(original) }
            checkingClose = false
            if let delegate = delegate as? NSObject, let selector {
                // This callback takes a BOOL and a raw context pointer. performSelector
                // bridges them to objects, corrupting AppKit's continuation context.
                typealias Callback = @convention(c) (AnyObject, Selector, NSDocument?, Bool, UnsafeMutableRawPointer?) -> Void
                let callback = unsafeBitCast(delegate.method(for: selector), to: Callback.self)
                callback(delegate, selector, owner, allowed, context)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        let documents = Set(editor.tabs.map(\.document))
        // Detach first: closing the final view of a document must not close a
        // different tab's window via NSDocument.close().
        (document as? NSDocument)?.removeWindowController(self)
        for tab in editor.tabs {
            tab.document.removeDocumentViewController(tab.controller)
            tab.controller.editor = nil
        }
        for document in documents where document.documentViewControllers.isEmpty { document.close() }
    }
}
