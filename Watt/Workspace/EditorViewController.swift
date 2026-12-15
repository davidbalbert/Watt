import Cocoa

final class EditorViewController: NSViewController {
    private(set) var layout: EditorLayout
    private(set) var panes: [UUID: DocumentPaneViewController]
    private(set) var focusedPane: DocumentPaneViewController
    var tabs: [DocumentTab] { layout.paneIDs.flatMap { panes[$0]?.tabs ?? [] } }
    var focusedTab: DocumentTab? { focusedPane.selectedTab }
    var windowController: EditorWindowController? { view.window?.windowController as? EditorWindowController }
    private var closingTabs: Set<UUID> = []

    init() {
        let pane = DocumentPaneViewController()
        focusedPane = pane
        panes = [pane.id: pane]
        layout = .pane(pane.id)
        super.init(nibName: nil, bundle: nil)
        pane.editor = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        render()
    }

    @discardableResult
    func open(_ document: Document) -> DocumentTab {
        if let existing = focusedPane.tabs.first(where: { $0.document === document }) {
            focusedPane.select(existing)
            return existing
        }
        return createTab(for: document)
    }

    @discardableResult
    func createTab(for document: Document) -> DocumentTab {
        let tab = DocumentTab(document: document)
        focusedPane.insert(tab)
        focusedPane.focusContent()
        return tab
    }

    func select(_ tab: DocumentTab) {
        location(of: tab)?.pane.select(tab)
    }

    @discardableResult
    func open(_ url: URL) async -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              values.isDirectory != true || values.isPackage == true else { return false }
        do {
            let document: Document?
            if let existing = DocumentController.shared.document(for: url) as? Document { document = existing }
            else {
                (DocumentController.shared as! DocumentController).skipNoteNextRecentDocument = true
                document = try await DocumentController.shared.openDocument(withContentsOf: url, display: false).0 as? Document
            }
            guard let document else { return false }
            // Restoring the sidebar selection must not select a different duplicate.
            if let focusedTab, focusedTab.document === document { focusedPane.select(focusedTab) }
            else { open(document) }
            return true
        } catch {
            if windowController != nil { enqueueErrorPresentation(error) }
            return false
        }
    }

    func tabStateDidChange(in pane: DocumentPaneViewController) {
        if pane === focusedPane { windowController?.synchronizeDocument() }
        changed()
    }

    @discardableResult
    func close(_ tab: DocumentTab) async -> Bool {
        guard let pane = location(of: tab)?.pane, closingTabs.insert(tab.id).inserted else { return false }
        defer { closingTabs.remove(tab.id) }
        // AppKit's save UI belongs to the focused document and its real window.
        if tab.document.isDocumentEdited, tab.document.documentViewControllers.count == 1 {
            pane.select(tab)
        }
        guard await tab.document.shouldCloseDocumentViewController(tab.controller) else { return false }
        remove(tab)
        if tab.document.documentViewControllers.isEmpty { tab.document.close() }
        return true
    }

    func remove(_ tab: DocumentTab) {
        guard let pane = location(of: tab)?.pane else { return }
        let removedSelection = pane.selectedTab === tab
        pane.remove(tab)
        tab.detach()
        if removedSelection { pane.focusContent() }
        if tabs.isEmpty, windowController?.emptyDocument == nil { view.window?.close() }
    }

    private func location(of tab: DocumentTab) -> (pane: DocumentPaneViewController, index: Int)? {
        for pane in panes.values {
            if let index = pane.tabs.firstIndex(where: { $0 === tab }) { return (pane, index) }
        }
        return nil
    }

    private func render() {
        guard isViewLoaded else { return }
        children = []
        addChild(focusedPane)
        let root: NSView = focusedPane.view
        view.subviews = [root]
        root.translatesAutoresizingMaskIntoConstraints = true
        root.frame = view.bounds
        root.autoresizingMask = [.width, .height]
        root.layoutSubtreeIfNeeded()
        changed()
    }

    private func changed() { view.window?.invalidateRestorableState() }

    func tabMenu(for tab: DocumentTab) -> NSMenu? {
        guard let (pane, index) = location(of: tab) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
            let item = TabMenuItem(title: title, action: action)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        func close(_ tabs: [DocumentTab]) {
            Task { for tab in tabs { if await !self.close(tab) { break } } }
        }
        item(String(localized: "Close Tab")) { close([tab]) }
        item(String(localized: "Close Other Tabs"), enabled: pane.tabs.count > 1) { close(pane.tabs.filter { $0 !== tab }) }
        item(String(localized: "Close Tabs to the Right"), enabled: index + 1 < pane.tabs.count) { close(Array(pane.tabs.dropFirst(index + 1))) }
        menu.addItem(.separator())
        item(String(localized: "Reveal in Finder"), enabled: tab.document.fileURL != nil) {
            if let url = tab.document.fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        let workspace = windowController as? WorkspaceWindowController
        item(String(localized: "Reveal in Sidebar"), enabled: tab.document.fileURL.map { workspace?.workspace.isInWorkspace($0) == true } ?? false) {
            if let url = tab.document.fileURL { workspace?.revealInSidebar(url) }
        }
        menu.addItem(.separator())
        item(String(localized: "Copy Path"), enabled: tab.document.fileURL != nil) { self.copyPath(tab, relativeTo: nil) }
        item(String(localized: "Copy Relative Path"), enabled: tab.document.fileURL != nil && workspace != nil) { self.copyPath(tab, relativeTo: workspace?.workspace.root.url) }
        menu.addItem(.separator())
        item(String(localized: "Rename…"), enabled: tab.document.fileURL != nil) {
            pane.select(tab)
            tab.document.rename(nil)
        }
        item(String(localized: "Move To…"), enabled: tab.document.fileURL != nil) {
            pane.select(tab)
            tab.document.move(nil)
        }
        return menu
    }

    private func copyPath(_ tab: DocumentTab, relativeTo root: URL?) {
        guard let url = tab.document.fileURL else { return }
        var path = url.path(percentEncoded: false)
        if let root {
            let a = root.standardizedFileURL.pathComponents, b = url.standardizedFileURL.pathComponents
            let common = zip(a, b).prefix(while: { $0 == $1 }).count
            path = (Array(repeating: "..", count: a.count - common) + b.dropFirst(common)).joined(separator: "/")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    struct Snapshot: Codable {
        struct DocumentState: Codable {
            var id: UUID
            var url: URL?
            var type: String
            var unsavedContents: Data?
            var fileModificationDate: Date?
        }
        struct TabState: Codable {
            var id: UUID
            var document: UUID
        }
        struct PaneState: Codable {
            var id: UUID
            var tabs: [TabState]
            var selected: UUID?
        }
        var layout: EditorLayout
        var documents: [DocumentState]
        var panes: [PaneState]
        var focused: UUID
    }

    func snapshot() -> Snapshot {
        var documents: [Snapshot.DocumentState] = []
        var seen: Set<ObjectIdentifier> = []
        let paneStates = layout.paneIDs.map { id in
            let pane = panes[id]!
            let states = pane.tabs.map { tab in
                let id = tab.document.editorRestorationID
                if seen.insert(ObjectIdentifier(tab.document)).inserted {
                    var contents: Data?
                    let url = tab.document.synchronousFileURL
                    if url == nil || tab.document.isDocumentEdited, case .text(let buffer) = tab.document.storage {
                        contents = Data(buffer.text)
                    }
                    documents.append(.init(id: id, url: url, type: tab.document.fileType ?? "public.plain-text",
                                           unsavedContents: contents, fileModificationDate: tab.document.fileModificationDate))
                }
                return Snapshot.TabState(id: tab.id, document: id)
            }
            return Snapshot.PaneState(id: id, tabs: states, selected: pane.selectedTab?.id)
        }
        return Snapshot(layout: layout, documents: documents, panes: paneStates, focused: focusedPane.id)
    }

    func restore(_ snapshot: Snapshot) async {
        var documents: [UUID: Document] = [:]
        let initialTabs = Set(tabs.map(\.id))
        let initial = focusedTab?.document
        let activeDocumentID = snapshot.panes.first(where: { $0.id == snapshot.focused }).flatMap { pane in
            pane.tabs.first(where: { $0.id == pane.selected })?.document
        }
        for state in snapshot.documents {
            do {
                if let existing = DocumentController.shared.documents.compactMap({ $0 as? Document }).first(where: { $0.editorRestorationID == state.id }) {
                    documents[state.id] = existing
                } else if let initial, (state.url != nil && state.url == initial.fileURL) || (state.url == nil && initial.fileURL == nil && state.id == activeDocumentID) {
                    documents[state.id] = initial
                } else if var url = state.url {
                    if let existing = DocumentController.shared.document(for: url) as? Document {
                        documents[state.id] = existing
                    } else {
                        do {
                            // NSDocument otherwise picks up the URL's cached pre-snapshot date.
                            url.removeCachedResourceValue(forKey: .contentModificationDateKey)
                            documents[state.id] = try await DocumentController.shared.openDocument(withContentsOf: url, display: false).0 as? Document
                        } catch {
                            guard state.unsavedContents != nil else { throw error }
                            let draft = try Document(type: "public.plain-text")
                            draft.displayName = String(localized: "Recovered Copy of \(url.lastPathComponent)")
                            DocumentController.shared.addDocument(draft)
                            documents[state.id] = draft
                        }
                    }
                } else {
                    let document = try Document(type: state.type)
                    DocumentController.shared.addDocument(document)
                    documents[state.id] = document
                }
                if let document = documents[state.id] {
                    document.editorRestorationID = state.id
                    if let data = state.unsavedContents {
                        document.restoreContents(data, baseDate: state.fileModificationDate)
                    }
                }
            } catch {
                if windowController != nil { enqueueErrorPresentation(error) }
            }
        }
        // File opens suspend on the main actor. Keep tabs the user opened meanwhile.
        let added = tabs.filter { !initialTabs.contains($0.id) }
        let selection = focusedTab
        for tab in tabs where initialTabs.contains(tab.id) { tab.detach() }
        panes = [:]
        layout = snapshot.layout
        for state in snapshot.panes {
            let pane = DocumentPaneViewController(id: state.id)
            pane.editor = self
            panes[pane.id] = pane
            for state in state.tabs {
                if let document = documents[state.document] { pane.insert(DocumentTab(document: document, id: state.id)) }
            }
            if let selected = pane.tabs.first(where: { $0.id == state.selected }) { pane.select(selected, focus: false) }
        }
        focusedPane = panes[snapshot.focused] ?? panes[layout.paneIDs[0]]!
        for tab in added { focusedPane.insert(tab) }
        if let selection { focusedPane.select(selection, focus: false) }
        render()
        windowController?.synchronizeDocument()
        focusedPane.focusContent()
    }
}

private final class TabMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func invoke() { handler() }
}
