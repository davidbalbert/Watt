import Cocoa

@MainActor
final class DocumentTab {
    let id: UUID
    let document: Document
    let controller: DocumentViewController

    init(document: Document, id: UUID = UUID()) {
        self.id = id
        self.document = document
        controller = document.makeDocumentViewController()
        document.addDocumentViewController(controller)
    }

    func detach() {
        document.removeDocumentViewController(controller)
        controller.editor = nil
    }
}

final class DocumentTabView: NSView, NSDraggingSource {
    static let pasteboardType = NSPasteboard.PasteboardType("com.davidbalbert.Watt.document-tab")
    static let height: CGFloat = 28
    private static let editedDot: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: 6.75, y: 6.75, width: 6.5, height: 6.5)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()

    let tab: DocumentTab
    weak var pane: DocumentPaneViewController?
    private let proxy: NSButton
    private let nameField = NSTextField(labelWithString: "")
    private let closeButton = NSButton(title: "", target: nil, action: nil)
    private var observations: [NSKeyValueObservation] = []
    private var hovering = false
    private var mouseDownLocation: NSPoint?
    private let isNativeProxy: Bool
    private var dragging = false

    var isSelected = false {
        didSet {
            if oldValue != isSelected, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let transition = CATransition()
                transition.type = .fade
                transition.duration = 0.12
                layer?.add(transition, forKey: "selection")
            }
            update()
        }
    }
    var showsTrailingSeparator = true { didSet { needsDisplay = true } }

    init(tab: DocumentTab, pane: DocumentPaneViewController) {
        self.tab = tab
        self.pane = pane
        let selector = NSSelectorFromString("setRepresentedURL:")
        if let type = NSClassFromString("NSThemeDocumentButton") as? NSButton.Type,
           type.instancesRespond(to: selector) {
            proxy = type.init(frame: .zero)
            isNativeProxy = true
        } else {
            proxy = NSButton(frame: .zero)
            isNativeProxy = false
        }
        super.init(frame: NSRect(x: 0, y: 0, width: 180, height: Self.height))
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        nameField.font = .systemFont(ofSize: 12)
        nameField.lineBreakMode = .byTruncatingMiddle
        closeButton.isBordered = false
        closeButton.font = .systemFont(ofSize: 14)
        closeButton.target = self
        closeButton.action = #selector(closeTab(_:))
        closeButton.setAccessibilityLabel(String(localized: "Close Tab"))
        if !isNativeProxy {
            proxy.isBordered = false
            proxy.imagePosition = .imageOnly
        }
        for child in [proxy, nameField, closeButton] { addSubview(child) }
        observations = [
            tab.document.observe(\.fileURL, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.update() }
            },
            tab.document.observe(\.isDocumentEdited, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.update() }
            },
            tab.document.observe(\.displayName, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.update()
                    self?.pane?.layoutTabs(revealSelection: true)
                }
            }
        ]
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var preferredWidth: CGFloat {
        // Measure the emphasized title so focus changes never move neighboring tabs.
        // NSTextField reserves two points on either side of its text cell.
        let title = tab.document.displayName as NSString
        return min(480, max(120, ceil(title.size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width) + 85))
    }

    override func layout() {
        super.layout()
        func frame(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
            NSRect(x: userInterfaceLayoutDirection == .rightToLeft ? bounds.width - x - width : x,
                   y: y, width: width, height: height)
        }
        // Equal 30pt padding around the icon/title group reserves the leading
        // close slot even when its control is hidden. Mirror all three together.
        closeButton.frame = frame(6, (bounds.height - 20) / 2, 20, 20)
        proxy.frame = frame(30, (bounds.height - 16) / 2, 16, 16)
        nameField.frame = frame(51, ceil((bounds.height - 17) / 2), max(0, bounds.width - 81), 17)
        nameField.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
                     NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if window != nil {
                NotificationCenter.default.addObserver(self, selector: #selector(windowStateChanged(_:)), name: name, object: nil)
            }
        }
        update()
    }

    @objc private func windowStateChanged(_ notification: Notification) { update() }

    func update() {
        let document = tab.document
        // AppKit reserves the classic dirty dot and faded proxy for documents
        // that require an explicit save, even before an in-place autosave runs.
        let showsEditedState = document.isDocumentEdited && !type(of: document).autosavesInPlace
        // The buffer's theme is independent of the chrome's appearance. A light
        // buffer in Dark Mode still needs a light, readable attached tab.
        if isSelected, let background = pane?.contentBackgroundColor.usingColorSpace(.deviceRGB) {
            let light = background.redComponent * 0.2126 + background.greenComponent * 0.7152 + background.blueComponent * 0.0722 > 0.5
            let contrast = pane?.view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            let highContrast = contrast == .accessibilityHighContrastAqua || contrast == .accessibilityHighContrastDarkAqua
            let name: NSAppearance.Name = light ? (highContrast ? .accessibilityHighContrastAqua : .aqua) : (highContrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
            if appearance?.name != name { appearance = NSAppearance(named: name) }
        } else if appearance != nil { appearance = nil }
        nameField.stringValue = document.displayName
        toolTip = document.fileURL?.path(percentEncoded: false) ?? document.displayName
        setAccessibilityLabel(document.displayName)
        setAccessibilityValue(isSelected ? 1 : 0)
        if isNativeProxy {
            proxy.perform(NSSelectorFromString("setRepresentedURL:"), with: document.fileURL)
            if document.fileURL == nil { proxy.image = NSWorkspace.shared.icon(for: .plainText) }
            let selector = NSSelectorFromString("setDocumentEdited:")
            if proxy.responds(to: selector) {
                typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(proxy.method(for: selector), to: Setter.self)(proxy, selector, showsEditedState)
            }
        } else {
            proxy.image = document.fileURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
                ?? NSImage(named: NSImage.multipleDocumentsName)
            proxy.alphaValue = showsEditedState ? 0.5 : 1
        }
        let active = window?.isMainWindow == true && NSApp.isActive
        let focused = pane?.editor?.focusedPane === pane && active
        nameField.textColor = isSelected && focused ? .labelColor : .secondaryLabelColor
        nameField.font = .systemFont(ofSize: 12, weight: isSelected && focused ? .medium : .regular)
        proxy.isHidden = dragging
        nameField.isHidden = dragging
        let showsEditedDot = !hovering && showsEditedState
        closeButton.title = showsEditedDot ? "" : "×"
        closeButton.image = showsEditedDot ? Self.editedDot : nil
        closeButton.imagePosition = showsEditedDot ? .imageOnly : .noImage
        closeButton.contentTintColor = showsEditedDot && focused ? .labelColor : .secondaryLabelColor
        closeButton.isHidden = dragging || (!hovering && !(isSelected && focused) && !showsEditedState)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 2)
        if isSelected || dragging {
            (dragging ? NSColor.editorTabHover : pane?.contentBackgroundColor ?? .textBackgroundColor).setFill()
            bounds.fill()
            NSColor.editorSeparator.setStroke()
            let path = NSBezierPath()
            path.move(to: NSPoint(x: pixel / 2, y: bounds.height))
            path.line(to: NSPoint(x: pixel / 2, y: 0))
            path.move(to: NSPoint(x: bounds.width - pixel / 2, y: 0))
            path.line(to: NSPoint(x: bounds.width - pixel / 2, y: bounds.height))
            path.lineWidth = pixel
            if dragging { path.setLineDash([3, 3], count: 2, phase: 0) }
            path.stroke()
            if !dragging {
                let active = window?.isMainWindow == true && NSApp.isActive
                let focused = pane?.editor?.focusedPane === pane && active
                let color = focused ? NSColor.editorTabFocus : NSColor.editorTabUnfocused
                color.withAlphaComponent(active ? 1 : 0.45).setFill()
                NSRect(x: 0, y: 0, width: bounds.width, height: 2).fill()
            }
        } else if hovering {
            NSColor.editorTabHover.setFill()
            bounds.fill()
        }
        NSColor.editorSeparator.setFill()
        if !isSelected || dragging {
            NSRect(x: 0, y: bounds.height - pixel, width: bounds.width, height: pixel).fill()
        }
        if showsTrailingSeparator && !dragging {
            NSRect(x: userInterfaceLayoutDirection == .rightToLeft ? 0 : bounds.width - pixel,
                   y: 8, width: pixel, height: bounds.height - 16).fill()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; update() }
    override func mouseExited(with event: NSEvent) { hovering = false; update() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if let event = NSApp.currentEvent,
           event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            return self
        }
        // AppKit can put private label views inside NSTextField. The whole label
        // belongs to the tab; only the proxy and close control track on their own.
        return hit.isDescendant(of: proxy) || hit.isDescendant(of: closeButton) ? hit : self
    }

    override func menu(for event: NSEvent) -> NSMenu? { pane?.editor?.tabMenu(for: tab) }

    override func mouseDown(with event: NSEvent) {
        pane?.select(tab)
        mouseDownLocation = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
        mouseDownLocation = nil
        let item = NSPasteboardItem()
        item.setString(tab.id.uuidString, forType: Self.pasteboardType)
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        let image = NSImage(size: bounds.size)
        closeButton.isHidden = true
        image.lockFocus()
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            rep.draw(in: bounds)
        }
        image.unlockFocus()
        // AppKit supplies the drag shadow. Keep the actual tab silhouette and
        // leave a quiet slot behind instead of showing two selected tabs.
        draggingItem.setDraggingFrame(bounds.offsetBy(dx: 0, dy: -2), contents: image)
        dragging = true
        update()
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        update()
        // Escape cancels without tearing the tab off. A rejected drop over an existing
        // window is also a cancellation, not a request for another window.
        let cancelled = NSApp.currentEvent.map { ($0.type == .keyDown || $0.type == .keyUp) && $0.keyCode == 53 } ?? false
        if operation.isEmpty, !cancelled,
           !NSApp.windows.contains(where: { $0.isVisible && $0.frame.contains(screenPoint) }) {
            pane?.editor?.moveToNewWindow(tab, at: screenPoint)
        }
    }

    override func accessibilityPerformPress() -> Bool { pane?.select(tab); return true }

    @objc private func closeTab(_ sender: Any?) {
        guard let editor = pane?.editor else { return }
        Task { await editor.close(tab) }
    }
}
