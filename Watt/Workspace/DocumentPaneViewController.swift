import Cocoa

final class DocumentPaneViewController: NSViewController, NSMenuDelegate {
    let id: UUID
    weak var editor: EditorViewController?
    private(set) var tabs: [DocumentTab] = []
    private(set) var selectedTab: DocumentTab?
    var documentViewController: DocumentViewController? { selectedTab?.controller }
    private let tabViewport = NSView()
    private let tabStrip = TabStripView()
    private let content = ContainerViewController()
    private var tabViews: [DocumentTabView] = []
    private var firstVisibleTab = 0
    private var tabAvailableWidth: CGFloat = 0
    private let overflowButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private var viewportWidth: NSLayoutConstraint!

    var contentBackgroundColor: NSColor {
        ((documentViewController?.view as? NSScrollView)?.documentView as? TextView)?.backgroundColor ?? .textBackgroundColor
    }

    init(id: UUID = UUID()) {
        self.id = id
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = PaneDropView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        root.pane = self
        view = root
        tabStrip.pane = self
        tabViewport.wantsLayer = true
        tabViewport.layer?.masksToBounds = true
        tabViewport.addSubview(tabStrip)
        overflowButton.isBordered = false
        overflowButton.bezelStyle = .accessoryBarAction
        overflowButton.imagePosition = .imageOnly
        overflowButton.contentTintColor = .secondaryLabelColor
        overflowButton.setAccessibilityLabel(String(localized: "All Tabs"))
        overflowButton.toolTip = String(localized: "All Tabs")
        overflowButton.menu?.delegate = self
        overflowButton.addItem(withTitle: "")
        addChild(content)
        root.documentContentView = content.view
        for child in [tabViewport, overflowButton, content.view] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.contentView.addSubview(child)
        }
        viewportWidth = tabViewport.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            tabViewport.leadingAnchor.constraint(equalTo: root.contentView.leadingAnchor),
            tabViewport.topAnchor.constraint(equalTo: root.contentView.topAnchor),
            tabViewport.heightAnchor.constraint(equalToConstant: DocumentTabView.height),
            viewportWidth,
            overflowButton.trailingAnchor.constraint(equalTo: root.contentView.trailingAnchor),
            overflowButton.topAnchor.constraint(equalTo: tabViewport.topAnchor),
            overflowButton.bottomAnchor.constraint(equalTo: tabViewport.bottomAnchor),
            overflowButton.widthAnchor.constraint(equalToConstant: 36),
            content.view.topAnchor.constraint(equalTo: tabViewport.bottomAnchor),
            content.view.leadingAnchor.constraint(equalTo: root.contentView.leadingAnchor),
            content.view.trailingAnchor.constraint(equalTo: root.contentView.trailingAnchor),
            content.view.bottomAnchor.constraint(equalTo: root.contentView.bottomAnchor)
        ])
        reconcileTabs()
    }

    func insert(_ tab: DocumentTab, at index: Int? = nil) {
        if let oldIndex = tabs.firstIndex(where: { $0 === tab }) { tabs.remove(at: oldIndex) }
        tabs.insert(tab, at: min(index ?? tabs.count, tabs.count))
        tab.controller.editor = editor
        selectedTab = tab
        if isViewLoaded {
            reconcileTabs()
            editor?.tabStateDidChange(in: self)
        }
    }

    func remove(_ tab: DocumentTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.remove(at: index)
        if selectedTab === tab { selectedTab = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)] }
        if isViewLoaded {
            reconcileTabs()
            editor?.tabStateDidChange(in: self)
        }
    }

    func select(_ tab: DocumentTab, focus: Bool = true) {
        guard tabs.contains(where: { $0 === tab }) else { return }
        if selectedTab !== tab {
            selectedTab = tab
            if isViewLoaded {
                updateSelection()
                editor?.tabStateDidChange(in: self)
            }
        }
        if isViewLoaded { layoutTabs(revealSelection: true) }
        if focus { editor?.focus(self) }
    }

    func updateSelectedTabChrome() { tabViews.first { $0.tab === selectedTab }?.update() }

    private func reconcileTabs() {
        let oldViews = tabViews
        let viewsByID = Dictionary(uniqueKeysWithValues: oldViews.map { ($0.tab.id, $0) })
        tabViews = tabs.map { tab in
            viewsByID[tab.id] ?? DocumentTabView(tab: tab, pane: self)
        }
        if tabStrip.subviews != tabViews { tabStrip.subviews = tabViews }
        updateSelection()
        layoutTabs(animated: !oldViews.isEmpty && oldViews != tabViews, revealSelection: true)
    }

    private func updateSelection() {
        if content.containedViewController !== selectedTab?.controller {
            content.containedViewController = selectedTab?.controller
        }
        for (index, tabView) in tabViews.enumerated() {
            let selected = tabView.tab === selectedTab
            if tabView.isSelected != selected { tabView.isSelected = selected }
            let showsSeparator = !selected
                && (index + 1 == tabViews.count || tabViews[index + 1].tab !== selectedTab)
            if tabView.showsTrailingSeparator != showsSeparator { tabView.showsTrailingSeparator = showsSeparator }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutTabs()
    }

    func layoutTabs(animated: Bool = false, revealSelection: Bool = false) {
        let rtl = view.userInterfaceLayoutDirection == .rightToLeft
        let available = max(0, view.bounds.width - 36)
        let widths = tabViews.map { min($0.preferredWidth, available) }
        firstVisibleTab = min(firstVisibleTab, max(0, tabs.count - 1))
        if revealSelection || available != tabAvailableWidth,
           let selected = tabs.firstIndex(where: { $0 === selectedTab }) {
            if selected < firstVisibleTab { firstVisibleTab = selected }
            while firstVisibleTab < selected && widths[firstVisibleTab...selected].reduce(0, +) > available {
                firstVisibleTab += 1
            }
        }
        var visibleWidth: CGFloat = 0
        var end = firstVisibleTab
        while end < widths.count && visibleWidth + widths[end] <= available {
            visibleWidth += widths[end]
            end += 1
        }
        // Backfill at the end, but don't undo a scroll past a narrow tab
        // when a wider tab still lies beyond the viewport.
        if end == widths.count || revealSelection || available > tabAvailableWidth {
            while firstVisibleTab > 0 && visibleWidth + widths[firstVisibleTab - 1] <= available {
                firstVisibleTab -= 1
                visibleWidth += widths[firstVisibleTab]
            }
        }
        tabAvailableWidth = available
        viewportWidth.constant = visibleWidth
        let totalWidth = widths.reduce(0, +)
        let offset = widths.prefix(firstVisibleTab).reduce(0, +)
        tabStrip.frame = NSRect(x: rtl ? visibleWidth - totalWidth + offset : -offset,
                               y: 0, width: totalWidth, height: DocumentTabView.height)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.14 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            var position: CGFloat = 0
            for (index, tabView) in tabViews.enumerated() {
                let width = widths[index]
                let frame = NSRect(x: rtl ? totalWidth - position - width : position, y: 0, width: width, height: DocumentTabView.height)
                position += width
                if context.duration > 0 { tabView.animator().frame = frame }
                else { tabView.frame = frame }
            }
        }
    }

    func scrollTabs(by offset: Int) {
        firstVisibleTab = min(max(0, firstVisibleTab + offset), max(0, tabs.count - 1))
        layoutTabs()
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        for tab in tabs {
            let item = NSMenuItem(title: tab.document.displayName, action: #selector(selectFromOverflow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tab.id
            item.state = tab === selectedTab ? .on : .off
            let icon = tab.document.fileURL.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .plainText)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
    }

    @objc private func selectFromOverflow(_ sender: NSMenuItem) {
        if let tab = tabs.first(where: { $0.id == sender.representedObject as? UUID }) { select(tab) }
    }

    func insertionIndex(at point: NSPoint) -> Int {
        tabViews.firstIndex(where: {
            view.userInterfaceLayoutDirection == .rightToLeft ? point.x > $0.frame.midX : point.x < $0.frame.midX
        }) ?? tabs.count
    }

    func accepts(_ source: DocumentTabView, at index: Int? = nil, edge: EditorViewController.Edge?) -> Bool {
        // A collapsing pane can still receive drag events until its view disappears.
        guard editor?.panes[id] === self, let origin = source.pane,
              origin.tabs.contains(where: { $0 === source.tab }) else { return false }
        return origin !== self || index != nil || (edge != nil && tabs.count > 1)
    }

    func drop(_ source: DocumentTabView, at index: Int? = nil, edge: EditorViewController.Edge? = nil) -> Bool {
        guard let editor, let origin = source.pane?.editor, accepts(source, at: index, edge: edge) else { return false }
        let splitEdge = tabs.isEmpty ? nil : edge
        let destination = splitEdge.map { editor.split(self, edge: $0, duplicatingDocument: false) } ?? self
        editor.move(source.tab, from: origin, to: destination, at: index)
        return true
    }

    func focusContent() {
        let target = (documentViewController?.view as? NSScrollView)?.documentView ?? documentViewController?.view ?? view
        view.window?.makeFirstResponder(target)
    }
}

private final class TabStripView: NSView {
    weak var pane: DocumentPaneViewController?
    private let insertionMarker = CALayer()
    private var scrollDelta: CGFloat = 0
    private var dragScrollEdge = 0
    private var nextDragScroll: TimeInterval = 0
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([DocumentTabView.pasteboardType, .fileURL])
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Tabs"))
        wantsLayer = true
        insertionMarker.backgroundColor = NSColor.editorDropOutline.cgColor
        insertionMarker.zPosition = 1
        insertionMarker.isHidden = true
        layer?.addSublayer(insertionMarker)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            insertionMarker.backgroundColor = NSColor.editorDropOutline.cgColor
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        if event.phase == .began { scrollDelta = 0 }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        scrollDelta += delta
        if !event.hasPreciseScrollingDeltas || abs(scrollDelta) >= 30 {
            let rtlHorizontal = userInterfaceLayoutDirection == .rightToLeft && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            if scrollDelta != 0 { pane?.scrollTabs(by: (scrollDelta < 0 ? 1 : -1) * (rtlHorizontal ? -1 : 1)) }
            scrollDelta = 0
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let pane else { return [] }
        let point = convert(sender.draggingLocation, from: nil)
        let visible = visibleRect
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let left = point.x < visible.minX + 16 && visible.minX > bounds.minX
        let right = point.x > visible.maxX - 16 && visible.maxX < bounds.maxX
        let scrollEdge = (left ? -1 : right ? 1 : 0) * (rtl ? -1 : 1)
        // AppKit sends periodic draggingUpdated calls even with a stationary pointer.
        let now = ProcessInfo.processInfo.systemUptime
        if scrollEdge != 0, scrollEdge != dragScrollEdge || now >= nextDragScroll {
            pane.scrollTabs(by: scrollEdge)
            nextDragScroll = now + 0.25
        }
        dragScrollEdge = scrollEdge
        let index = pane.insertionIndex(at: convert(sender.draggingLocation, from: nil))
        let insertionX: CGFloat
        if index < subviews.count { insertionX = rtl ? subviews[index].frame.maxX : subviews[index].frame.minX }
        else { insertionX = (rtl ? subviews.last?.frame.minX : subviews.last?.frame.maxX) ?? 0 }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        insertionMarker.frame = CGRect(x: max(0, insertionX - 1), y: 2, width: 2, height: 29)
        insertionMarker.isHidden = false
        CATransaction.commit()
        return sender.draggingSource is DocumentTabView ? .move : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { clearMarker() }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { clearMarker() }
    private func clearMarker() {
        insertionMarker.isHidden = true
        dragScrollEdge = 0
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearMarker() }
        guard let pane, let editor = pane.editor else { return false }
        let index = pane.insertionIndex(at: convert(sender.draggingLocation, from: nil))
        if let source = sender.draggingSource as? DocumentTabView { return pane.drop(source, at: index) }
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        Task {
            var insertion = index
            for url in urls {
                if await editor.open(url, in: pane, at: insertion) { insertion += 1 }
            }
        }
        return true
    }
}

// Registered on the pane, rather than an overlay above the editor: NSTextInput and
// ordinary file drops keep reaching the document view unless we're moving a tab.
private final class PaneDropView: NSView {
    weak var pane: DocumentPaneViewController?
    weak var documentContentView: NSView?
    let contentView = NSView()
    private var edge: EditorViewController.Edge?
    private let highlight = CALayer()
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView.frame = bounds
        addSubview(contentView)
        registerForDraggedTypes([DocumentTabView.pasteboardType])
        wantsLayer = true
        layer?.masksToBounds = true
        highlight.backgroundColor = NSColor.editorDropFill.cgColor
        highlight.borderColor = NSColor.editorDropOutline.cgColor
        highlight.borderWidth = 2
        highlight.cornerRadius = 7
        highlight.zPosition = 1
        highlight.isHidden = true
        layer?.addSublayer(highlight)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            highlight.backgroundColor = NSColor.editorDropFill.cgColor
            highlight.borderColor = NSColor.editorDropOutline.cgColor
        }
        pane?.updateSelectedTabChrome()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.editorTabStrip.setFill()
        bounds.fill()
        let pixel = 1 / (window?.backingScaleFactor ?? 2)
        NSColor.editorSeparator.setFill()
        NSRect(x: 0, y: DocumentTabView.height - pixel, width: bounds.width, height: pixel).fill()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        // Below the minimum pane size, animate clipping instead of asking AppKit
        // to fit a tab strip and a scroll view into a zero-sized rectangle.
        contentView.frame = NSRect(x: 0, y: 0, width: max(100, bounds.width), height: max(100, bounds.height))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let documentContentView else { return [] }
        let contentRect = convert(documentContentView.bounds, from: documentContentView)
        let p = convert(sender.draggingLocation, from: nil)
        // The tab strip owns reordering. All split targets, including the top
        // edge, are measured within the actual editor content below it.
        guard contentRect.contains(p) else {
            edge = nil
            highlight.isHidden = true
            return []
        }
        let x = min(60, contentRect.width * 0.22), y = min(60, contentRect.height * 0.22)
        if pane?.tabs.isEmpty == true { edge = nil }
        else if p.x < contentRect.minX + x { edge = .left }
        else if p.x > contentRect.maxX - x { edge = .right }
        else if p.y < contentRect.minY + y { edge = .up }
        else if p.y > contentRect.maxY - y { edge = .down }
        else { edge = nil }
        guard let source = sender.draggingSource as? DocumentTabView, pane?.accepts(source, edge: edge) == true else {
            highlight.isHidden = true
            return []
        }
        var rect = contentRect
        switch edge {
        case .left: rect.size.width /= 2
        case .right: rect.origin.x = rect.midX; rect.size.width /= 2
        case .up: rect.size.height /= 2
        case .down: rect.origin.y = rect.midY; rect.size.height /= 2
        case nil: break
        }
        let target = rect.insetBy(dx: 4, dy: 4)
        if highlight.isHidden || highlight.frame != target {
            // Animate only the overlay, never editor layout. Core Animation
            // retargets an in-flight implicit animation from its presentation state.
            let animate = !highlight.isHidden && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            CATransaction.begin()
            CATransaction.setDisableActions(!animate)
            CATransaction.setAnimationDuration(0.16)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            if !animate { highlight.removeAllAnimations() }
            highlight.frame = target
            highlight.isHidden = false
            CATransaction.commit()
        }
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { highlight.isHidden = true }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { highlight.isHidden = true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlight.isHidden = true
        guard let pane, let source = sender.draggingSource as? DocumentTabView else { return false }
        return pane.drop(source, edge: edge)
    }
}
