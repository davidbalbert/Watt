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
        let root = PaneView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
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

    func insert(_ tab: DocumentTab) {
        tabs.append(tab)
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

    func focusContent() {
        let target = (documentViewController?.view as? NSScrollView)?.documentView ?? documentViewController?.view ?? view
        view.window?.makeFirstResponder(target)
    }
}

private final class TabStripView: NSView {
    weak var pane: DocumentPaneViewController?
    private var scrollDelta: CGFloat = 0
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Tabs"))
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
}

private final class PaneView: NSView {
    weak var pane: DocumentPaneViewController?
    let contentView = NSView()
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView.frame = bounds
        addSubview(contentView)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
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
}
