import Cocoa

final class EditorViewController: NSViewController, NSSplitViewDelegate {
    enum Edge: Int { case left, right, up, down }

    private(set) var layout: EditorLayout
    private(set) var panes: [UUID: DocumentPaneViewController]
    private(set) var focusedPane: DocumentPaneViewController
    var tabs: [DocumentTab] { layout.paneIDs.flatMap { panes[$0]?.tabs ?? [] } }
    var focusedTab: DocumentTab? { focusedPane.selectedTab }
    var windowController: EditorWindowController? { view.window?.windowController as? EditorWindowController }
    private var splitViews: [UUID: EditorSplitView] = [:]
    private var focusMonitor: Any?
    private var animation: SplitAnimation?
    private var closingTabs: Set<UUID> = []
    private var rendering = false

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

    override func viewDidAppear() {
        super.viewDidAppear()
        if focusMonitor == nil {
            focusMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, event.window === self.view.window, let parent = self.view.superview,
                      let hit = self.view.hitTest(parent.convert(event.locationInWindow, from: nil)) else { return event }
                if let pane = self.panes.values.first(where: { hit.isDescendant(of: $0.view) }) {
                    self.focus(pane, makeFirstResponder: false)
                }
                return event
            }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if let focusMonitor { NSEvent.removeMonitor(focusMonitor); self.focusMonitor = nil }
    }

    @discardableResult
    func open(_ document: Document, in pane: DocumentPaneViewController? = nil, at index: Int? = nil) -> DocumentTab {
        let pane = pane ?? focusedPane
        if let existing = pane.tabs.first(where: { $0.document === document }) {
            pane.select(existing)
            return existing
        }
        return createTab(for: document, in: pane, at: index)
    }

    @discardableResult
    func createTab(for document: Document, in pane: DocumentPaneViewController? = nil, at index: Int? = nil) -> DocumentTab {
        let pane = pane ?? focusedPane
        let tab = DocumentTab(document: document)
        pane.insert(tab, at: index)
        focus(pane)
        return tab
    }

    func select(_ tab: DocumentTab) {
        location(of: tab)?.pane.select(tab)
    }

    // Only newly inserted tabs consume a slot in a multi-file drop.
    @discardableResult
    func open(_ url: URL, in pane: DocumentPaneViewController? = nil, at index: Int? = nil) async -> Bool {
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
            // An open panel or file read can finish after its target pane was closed.
            let destination = pane.flatMap { panes[$0.id] } ?? focusedPane
            // Restoring the sidebar selection must not select a different duplicate.
            if let selected = destination.selectedTab, selected.document === document {
                destination.select(selected)
                return false
            }
            let count = destination.tabs.count
            open(document, in: destination, at: index)
            return destination.tabs.count > count
        } catch {
            if windowController != nil { enqueueErrorPresentation(error) }
            return false
        }
    }

    func focus(_ pane: DocumentPaneViewController, makeFirstResponder: Bool = true) {
        if focusedPane !== pane {
            let previous = focusedPane
            // Setting the responder below can notify us again for this pane.
            focusedPane = pane
            previous.updateSelectedTabChrome()
            pane.updateSelectedTabChrome()
            windowController?.synchronizeDocument()
            changed()
        }
        if makeFirstResponder { pane.focusContent() }
    }

    func tabStateDidChange(in pane: DocumentPaneViewController) {
        if pane === focusedPane { windowController?.synchronizeDocument() }
        changed()
    }

    func focus(direction: Edge) {
        let origin = view.convert(focusedPane.view.bounds, from: focusedPane.view)
        let horizontal = direction == .left || direction == .right
        // Layout order breaks ties when two neighbors are equally close.
        let candidates = layout.paneIDs.compactMap { id -> (DocumentPaneViewController, (CGFloat, CGFloat))? in
            guard let pane = panes[id], pane !== focusedPane else { return nil }
            let rect = view.convert(pane.view.bounds, from: pane.view)
            let gap = switch direction {
            case .left: origin.minX - rect.maxX
            case .right: rect.minX - origin.maxX
            case .up: rect.minY - origin.maxY
            case .down: origin.minY - rect.maxY
            }
            let overlaps = horizontal ? rect.maxY > origin.minY && rect.minY < origin.maxY
                                      : rect.maxX > origin.minX && rect.minX < origin.maxX
            guard gap >= 0, overlaps else { return nil }
            let cross = horizontal ? abs(rect.midY - origin.midY) : abs(rect.midX - origin.midX)
            return (pane, (gap, cross))
        }
        if let pane = candidates.min(by: { $0.1 < $1.1 })?.0 { focus(pane) }
    }

    @discardableResult
    func split(_ pane: DocumentPaneViewController, edge: Edge, duplicatingDocument: Bool = true, animated: Bool = true) -> DocumentPaneViewController {
        finishAnimation()
        let newPane = DocumentPaneViewController()
        newPane.editor = self
        panes[newPane.id] = newPane
        if duplicatingDocument, let selected = pane.selectedTab {
            newPane.insert(DocumentTab(document: selected.document))
        }
        let before = edge == .left || edge == .up
        let splitID = UUID()
        let first = EditorLayout.pane(before ? newPane.id : pane.id)
        let second = EditorLayout.pane(before ? pane.id : newPane.id)
        let axis: EditorLayout.Axis = edge == .left || edge == .right ? .vertical : .horizontal
        layout = layout.replacing(pane.id, with: .split(splitID, axis, 0.5, first, second))
        render()
        focus(newPane)
        if animated, let split = splitViews[splitID] { animate(split, from: before ? 0 : 1, to: 0.5) {} }
        return newPane
    }

    func close(_ tabs: [DocumentTab]) {
        Task {
            for tab in tabs {
                if await !close(tab) { break }
            }
        }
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
        removeEmptyPane(pane)
        if removedSelection, focusedPane === pane { pane.focusContent() }
        if tabs.isEmpty, windowController?.emptyDocument == nil { view.window?.close() }
    }

    private func removeEmptyPane(_ pane: DocumentPaneViewController) {
        guard pane.tabs.isEmpty, panes.count > 1 else { return }
        finishAnimation()
        guard let parent = pane.view.superview as? EditorSplitView else { return }
        let first = parent.subviews.first === pane.view
        // Only the views outlive the removal. Focus and restoration must already
        // see the surviving panes while the divider animates.
        layout = layout.removing(pane.id)!
        panes.removeValue(forKey: pane.id)
        if focusedPane === pane { focus(panes[layout.paneIDs[0]]!) }
        animate(parent, from: parent.ratio, to: first ? 0 : 1) { [weak self] in
            guard let self else { return }
            self.render()
            self.focusedPane.focusContent()
        }
    }

    private func location(of tab: DocumentTab) -> (pane: DocumentPaneViewController, index: Int)? {
        for pane in panes.values {
            if let index = pane.tabs.firstIndex(where: { $0 === tab }) { return (pane, index) }
        }
        return nil
    }

    func move(_ tab: DocumentTab, from source: EditorViewController, to destination: DocumentPaneViewController, at index: Int? = nil) {
        guard let (oldPane, oldIndex) = source.location(of: tab) else { return }
        if oldPane !== destination { oldPane.remove(tab) }
        let insertion = index.map { oldPane === destination && oldIndex < $0 ? $0 - 1 : $0 }
        destination.insert(tab, at: insertion)
        focus(destination)
        source.removeEmptyPane(oldPane)
        if source !== self, source.tabs.isEmpty, source.windowController?.emptyDocument == nil { source.view.window?.close() }
    }

    func moveToNewWindow(_ tab: DocumentTab, at point: NSPoint? = nil) {
        let controller = EditorWindowController()
        controller.loadWindowIfNeeded()
        controller.editor.move(tab, from: self, to: controller.editor.focusedPane)
        if let point { controller.window?.setFrameTopLeftPoint(point) }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private func render() {
        guard isViewLoaded else { return }
        rendering = true
        defer { rendering = false }
        // Reuse leaf controllers and split views. Only structural changes come here;
        // selecting a tab never rebuilds the split hierarchy.
        for pane in panes.values { pane.view.removeFromSuperview() }
        // Intermediate frames while reparenting aren't user divider changes.
        for split in splitViews.values {
            split.delegate = nil
            split.subviews = []
            split.removeFromSuperview()
        }
        children = []
        var used: Set<UUID> = []
        func makeView(_ node: EditorLayout) -> NSView {
            switch node {
            case .pane(let id):
                let pane = panes[id]!
                addChild(pane)
                return pane.view
            case .split(let id, let axis, let ratio, let first, let second):
                used.insert(id)
                let split = splitViews[id] ?? EditorSplitView(id: id)
                splitViews[id] = split
                split.isVertical = axis == .vertical
                split.ratio = ratio
                for child in [makeView(first), makeView(second)] {
                    // NSSplitView supplies edge/stack constraints. Autoresizing
                    // constraints would also pin the child's old frame mid-animation.
                    child.translatesAutoresizingMaskIntoConstraints = false
                    split.addArrangedSubview(child)
                }
                split.delegate = self
                return split
            }
        }
        let root = makeView(layout)
        splitViews = splitViews.filter { used.contains($0.key) }
        view.subviews = [root]
        root.translatesAutoresizingMaskIntoConstraints = true
        root.frame = view.bounds
        root.autoresizingMask = [.width, .height]
        root.layoutSubtreeIfNeeded()
        func positionDividers(_ node: EditorLayout) {
            guard case .split(let id, _, let ratio, let first, let second) = node,
                  let split = splitViews[id] else { return }
            split.setDividerRatio(ratio)
            split.layoutSubtreeIfNeeded()
            positionDividers(first)
            positionDividers(second)
        }
        positionDividers(layout)
        changed()
    }

    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        drawnRect.insetBy(dx: splitView.isVertical ? -7.5 : 0, dy: splitView.isVertical ? 0 : -7.5)
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { proposedMinimumPosition + 100 }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { proposedMaximumPosition - 100 }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !rendering, let split = notification.object as? EditorSplitView, split.subviews.count == 2 else { return }
        let length = (split.isVertical ? split.bounds.width : split.bounds.height) - split.dividerThickness
        guard length > 0 else { return }
        let first = split.subviews[0].frame
        split.ratio = (split.isVertical ? first.width : first.height) / length
        if animation == nil { layout.setRatio(split.ratio, for: split.id); changed() }
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        guard let split = splitView as? EditorSplitView else { return }
        let desiredRatio = split.ratio
        split.adjustSubviews()
        split.setDividerRatio(desiredRatio)
    }

    private func animate(_ split: EditorSplitView, from start: Double, to end: Double, completion: @escaping () -> Void) {
        finishAnimation()
        func set(_ fraction: Double) {
            split.setDividerRatio(fraction)
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { set(end); completion(); return }
        set(start)
        let animation = SplitAnimation { progress in set(start + (end - start) * progress) } completion: { [weak self] in
            self?.animation = nil
            set(end)
            self?.layout.setRatio(end, for: split.id)
            completion()
            self?.changed()
        }
        self.animation = animation
        animation.start()
    }

    private func finishAnimation() { animation?.finish() }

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
        item(String(localized: "Close Tab")) { self.close([tab]) }
        item(String(localized: "Close Other Tabs"), enabled: pane.tabs.count > 1) { self.close(pane.tabs.filter { $0 !== tab }) }
        item(String(localized: "Close Tabs to the Right"), enabled: index + 1 < pane.tabs.count) { self.close(Array(pane.tabs.dropFirst(index + 1))) }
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
        menu.addItem(.separator())
        item(String(localized: "Split Right")) { pane.select(tab); self.split(pane, edge: .right) }
        item(String(localized: "Split Down")) { pane.select(tab); self.split(pane, edge: .down) }
        item(String(localized: "Move Tab to New Window")) { self.moveToNewWindow(tab) }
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
        let discarded = Document.discardedEditorRestorationIDs
        let states = snapshot.documents.filter { $0.url != nil || !discarded.contains($0.id.uuidString) }
        if snapshot.documents.contains(where: { discarded.contains($0.id.uuidString) }) { changed() }
        // Keep the initial editor when every document in the old window was discarded.
        if states.isEmpty && !snapshot.documents.isEmpty { return }

        var documents: [UUID: Document] = [:]
        let initialTabs = Set(tabs.map(\.id))
        let initial = focusedTab?.document
        let activeDocumentID = snapshot.panes.first(where: { $0.id == snapshot.focused }).flatMap { pane in
            pane.tabs.first(where: { $0.id == pane.selected })?.document
        }
        for state in states {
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
                            guard state.unsavedContents != nil, !discarded.contains(state.id.uuidString) else { throw error }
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
                // Keep a named tab after Don't Save, but use its disk contents
                // and a fresh ID so a later crash can restore new edits.
                if let document = documents[state.id], !discarded.contains(state.id.uuidString) {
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
        for id in layout.paneIDs where panes[id]?.tabs.isEmpty == true {
            guard let remaining = layout.removing(id) else { break }
            layout = remaining
            panes.removeValue(forKey: id)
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

private final class EditorSplitView: NSSplitView {
    let id: UUID
    var ratio: Double = 0.5

    init(id: UUID) {
        self.id = id
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var dividerThickness: CGFloat { 1 / (window?.backingScaleFactor ?? 2) }

    override func drawDivider(in rect: NSRect) {
        NSColor.editorDivider.setFill()
        rect.fill()
    }

    func setDividerRatio(_ ratio: Double) {
        self.ratio = ratio
        guard subviews.count == 2 else { return }
        let available = max(0, (isVertical ? bounds.width : bounds.height) - dividerThickness)
        let scale = window?.backingScaleFactor ?? 2
        setPosition((available * ratio * scale).rounded() / scale, ofDividerAt: 0)
    }
}

// Animate actual split geometry so soft-wrapped text reflows on every frame.
// Layer transforms would stretch cached text and expose blank strips.
private final class SplitAnimation: NSAnimation, NSAnimationDelegate {
    private let tick: (Double) -> Void
    private var completion: (() -> Void)?
    init(tick: @escaping (Double) -> Void, completion: @escaping () -> Void) {
        self.tick = tick
        self.completion = completion
        super.init(duration: 0.15, animationCurve: .easeInOut)
        animationBlockingMode = .nonblocking
        frameRate = 60
        delegate = self
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var currentProgress: NSAnimation.Progress { didSet { tick(Double(currentValue)) } }
    func animationDidEnd(_ animation: NSAnimation) { finish() }
    func finish() {
        stop()
        let completion = completion
        self.completion = nil
        completion?()
    }
}
