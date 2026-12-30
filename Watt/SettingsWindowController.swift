import Cocoa

final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
    private static let general = NSToolbarItem.Identifier("general")
    private static let appearance = NSToolbarItem.Identifier("appearance")
    private var pane = general
    private let defaults = UserDefaults.standard
    private var cards: [ThemePreviewButton] = []
    private var appearanceCards: [AppearancePreviewButton] = []
    private let body = NSStackView()
    private weak var fontSizeField: NSTextField?
    private weak var fontSizeStepper: NSStepper?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 380),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = String(localized: "General")
        window.identifier = NSUserInterfaceItemIdentifier("Settings")
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        let toolbar = NSToolbar(identifier: "Settings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        toolbar.selectedItemIdentifier = Self.general
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 24
        rebuild()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.general, Self.appearance]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = identifier == Self.general ? String(localized: "General") : String(localized: "Appearance")
        item.image = NSImage(systemSymbolName: identifier == Self.general ? "gearshape" : "paintpalette",
                             accessibilityDescription: item.label)
        item.target = self
        item.action = #selector(selectPane(_:))
        return item
    }

    @objc private func selectPane(_ sender: NSToolbarItem) {
        pane = sender.itemIdentifier
        window?.toolbar?.selectedItemIdentifier = pane
        rebuild()
    }

    private func rebuild() {
        guard let window else { return }
        cards = []
        appearanceCards = []
        body.arrangedSubviews.forEach { body.removeArrangedSubview($0); $0.removeFromSuperview() }
        if pane == Self.general { buildGeneral() } else { buildAppearance() }

        let content = NSView()
        body.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(body)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: content.topAnchor, constant: 28),
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            body.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -28),
        ])
        window.contentView = content
        window.title = pane == Self.general ? String(localized: "General") : String(localized: "Appearance")
        window.setContentSize(NSSize(width: 640, height: content.fittingSize.height))
    }

    private func label(_ text: String, small: Bool = false) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: small ? 11 : 13)
        field.textColor = small ? .secondaryLabelColor : .labelColor
        return field
    }

    private func column(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    @discardableResult
    private func section(_ title: String?, rows: [(String, NSView)]) -> NSGridView {
        var cells: [[NSView]] = []
        if let title {
            let heading = label(title)
            heading.font = .boldSystemFont(ofSize: 13)
            cells.append([NSView(), heading])
        }
        cells += rows.map { title, control in
            let field = label(title)
            field.alignment = .right
            return [field, control]
        }
        let grid = NSGridView(views: cells)
        grid.columnSpacing = 16
        grid.rowSpacing = 12
        grid.column(at: 0).width = 112
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .fill
        grid.yPlacement = .top
        body.addArrangedSubview(grid)
        grid.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        return grid
    }

    private func buildGeneral() {
        let automatic = NSButton(radioButtonWithTitle: String(localized: "Automatically save files"),
                                 target: self, action: #selector(changeSavingMode(_:)))
        automatic.tag = 0
        automatic.state = defaults.autosaveMode == .inPlace ? .on : .off
        let manual = NSButton(radioButtonWithTitle: String(localized: "Save manually"),
                              target: self, action: #selector(changeSavingMode(_:)))
        manual.tag = 1
        manual.state = defaults.autosaveMode == .inPlace ? .off : .on
        let recovery = NSButton(checkboxWithTitle: String(localized: "Save recovery copies"),
                                target: self, action: #selector(changeRecoveryCopies(_:)))
        recovery.state = defaults.savesRecoveryCopies ? .on : .off
        let detail = label(String(localized: "Keeps unsaved changes for crash recovery. Your files change only when you save."), small: true)
        detail.widthAnchor.constraint(equalToConstant: 380).isActive = true
        let recoveryOptions = column([recovery, detail], spacing: 4)
        recoveryOptions.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 0)
        let options = column([automatic, manual, recoveryOptions], spacing: 10)
        options.detachesHiddenViews = false
        recoveryOptions.isHidden = defaults.autosaveMode == .inPlace
        let grid = section(nil, rows: [(String(localized: "Saving:"), options)])
        let savingLabel = grid.cell(atColumnIndex: 0, rowIndex: 0)
        savingLabel.yPlacement = .none
        savingLabel.contentView!.firstBaselineAnchor.constraint(equalTo: automatic.firstBaselineAnchor).isActive = true
    }

    private func buildAppearance() {
        let editorFont = defaults.editorFont
        let family = NSPopUpButton()
        family.addItem(withTitle: String(localized: "System Monospaced"))
        family.menu?.addItem(.separator())
        family.addItems(withTitles: NSFontManager.shared.availableFontFamilies.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        if !defaults.editorFontFamily.isEmpty { family.selectItem(withTitle: defaults.editorFontFamily) }
        family.target = self
        family.action = #selector(changeFontFamily(_:))
        family.setAccessibilityLabel(String(localized: "Editor font"))
        family.widthAnchor.constraint(equalToConstant: 242).isActive = true
        let size = NSTextField()
        let formatter = NumberFormatter()
        formatter.minimum = 6
        formatter.maximum = 72
        formatter.maximumFractionDigits = 1
        size.formatter = formatter
        size.doubleValue = editorFont.pointSize
        size.alignment = .right
        size.target = self
        size.action = #selector(changeFontSize(_:))
        size.cell?.sendsActionOnEndEditing = true
        size.setAccessibilityLabel(String(localized: "Font size"))
        size.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let stepper = NSStepper()
        stepper.minValue = 6
        stepper.maxValue = 72
        stepper.increment = 1
        stepper.doubleValue = editorFont.pointSize
        stepper.target = self
        stepper.action = #selector(changeFontSize(_:))
        stepper.setAccessibilityLabel(String(localized: "Font size"))
        fontSizeField = size
        fontSizeStepper = stepper
        let fontRow = NSStackView(views: [family, size, label(String(localized: "pt")), stepper])
        fontRow.spacing = 8
        fontRow.alignment = .centerY
        let insertionPoint = NSButton(checkboxWithTitle: String(localized: "Use system insertion point"),
                                      target: self, action: #selector(changeInsertionPoint(_:)))
        insertionPoint.state = defaults.insertionPointStyle == .system ? .on : .off
        let insertionPointDetail = label(String(localized: "Uses macOS's insertion point style and animations."), small: true)
        let insertionPointRow = column([insertionPoint, insertionPointDetail], spacing: 4)
        let fontGrid = section(String(localized: "Editor"), rows: [
            (String(localized: "Font:"), fontRow),
            (String(localized: "Insertion point:"), insertionPointRow),
        ])
        let fontLabel = fontGrid.cell(atColumnIndex: 0, rowIndex: 1)
        fontLabel.yPlacement = .none
        fontLabel.contentView!.firstBaselineAnchor.constraint(equalTo: family.firstBaselineAnchor).isActive = true
        let insertionPointLabel = fontGrid.cell(atColumnIndex: 0, rowIndex: 2)
        insertionPointLabel.yPlacement = .none
        insertionPointLabel.contentView!.firstBaselineAnchor.constraint(equalTo: insertionPoint.firstBaselineAnchor).isActive = true

        let appearances = NSStackView()
        appearances.spacing = 6
        appearances.alignment = .top
        for (index, mode) in UserDefaults.AppearanceMode.allCases.enumerated() {
            let card = AppearancePreviewButton(mode: mode)
            card.tag = index
            card.target = self
            card.action = #selector(changeAppearance(_:))
            appearances.addArrangedSubview(card)
            appearanceCards.append(card)
        }
        let previews = NSStackView()
        previews.spacing = 6
        previews.alignment = .top
        for (index, name) in Theme.Name.allCases.enumerated() {
            let card = ThemePreviewButton(name: name)
            card.tag = index
            card.target = self
            card.action = #selector(selectTheme(_:))
            previews.addArrangedSubview(card)
            cards.append(card)
        }
        refreshSelection()
        section(String(localized: "Themes"), rows: [
            (String(localized: "Appearance:"), appearances),
            (String(localized: "Theme:"), previews),
        ])
    }

    private func refreshSelection() {
        for card in cards {
            card.state = Theme.Name.allCases[card.tag] == defaults.editorTheme ? .on : .off
            card.appearanceMode = defaults.appearanceMode
        }
        for card in appearanceCards {
            card.state = UserDefaults.AppearanceMode.allCases[card.tag] == defaults.appearanceMode ? .on : .off
        }
    }

    @objc private func selectTheme(_ sender: ThemePreviewButton) {
        defaults.editorTheme = Theme.Name.allCases[sender.tag]
        refreshSelection()
    }

    @objc private func changeAppearance(_ sender: AppearancePreviewButton) {
        defaults.appearanceMode = UserDefaults.AppearanceMode.allCases[sender.tag]
        NSApp.appearance = defaults.appearanceMode.appearance
        refreshSelection()
    }

    @objc private func changeSavingMode(_ sender: NSButton) {
        // Remember the manual-saving choice before changing the legacy mode.
        let savesRecoveryCopies = defaults.savesRecoveryCopies
        defaults.savesRecoveryCopies = savesRecoveryCopies
        let mode: UserDefaults.AutosaveMode = sender.tag == 0 ? .inPlace : (savesRecoveryCopies ? .recovery : .manual)
        Task {
            await (NSDocumentController.shared as! DocumentController).setAutosaveMode(mode)
            rebuild()
        }
    }

    @objc private func changeRecoveryCopies(_ sender: NSButton) {
        let mode: UserDefaults.AutosaveMode = sender.state == .on ? .recovery : .manual
        Task {
            await (NSDocumentController.shared as! DocumentController).setAutosaveMode(mode)
            rebuild()
        }
    }

    @objc private func changeFontFamily(_ sender: NSPopUpButton) {
        if sender.indexOfSelectedItem == 0 {
            defaults.editorFontFamily = ""
        } else if let name = sender.titleOfSelectedItem {
            defaults.editorFontFamily = name
        }
    }

    @objc private func changeFontSize(_ sender: NSControl) {
        defaults.editorFontSize = sender.doubleValue
        fontSizeField?.doubleValue = defaults.editorFontSize
        fontSizeStepper?.doubleValue = defaults.editorFontSize
    }

    @objc private func changeInsertionPoint(_ sender: NSButton) {
        defaults.insertionPointStyle = sender.state == .on ? .system : .watt
    }
}

private class SettingsPreviewButton: NSButton {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var state: NSControl.StateValue {
        didSet { needsDisplay = true }
    }
    override var intrinsicContentSize: NSSize {
        NSSize(width: 100, height: 88)
    }

    init(title: String) {
        super.init(frame: .zero)
        self.title = title
        setButtonType(.radio)
        // Track the whole card, not just the native radio glyph and title.
        isBordered = true
        focusRingType = .exterior
        setAccessibilityLabel(title)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: intrinsicContentSize.width).isActive = true
        heightAnchor.constraint(equalToConstant: intrinsicContentSize.height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let border = NSRect(x: 3, y: 3, width: bounds.width - 6, height: bounds.height - 32)
        let preview = border.insetBy(dx: 3, dy: 3)
        let imageOutline = NSBezierPath(roundedRect: preview, xRadius: 3, yRadius: 3)
        NSGraphicsContext.saveGraphicsState()
        imageOutline.addClip()
        drawPreview(in: preview)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke()
        imageOutline.stroke()
        if state == .on {
            NSColor.controlAccentColor.setStroke()
            let outline = NSBezierPath(roundedRect: border, xRadius: 6, yRadius: 6)
            outline.lineWidth = 3
            outline.stroke()
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: state == .on ? .semibold : .regular),
            .foregroundColor: NSColor.labelColor,
        ]
        let size = title.size(withAttributes: attrs)
        title.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: bounds.height - 21), withAttributes: attrs)
    }

    func drawPreview(in rect: NSRect) {}

    override func keyDown(with event: NSEvent) {
        guard [123, 124, 125, 126].contains(event.keyCode),
              let siblings = superview?.subviews.compactMap({ $0 as? SettingsPreviewButton }),
              let index = siblings.firstIndex(of: self) else {
            super.keyDown(with: event)
            return
        }
        let step = event.keyCode == 123 || event.keyCode == 126 ? -1 : 1
        let next = siblings[(index + step + siblings.count) % siblings.count]
        window?.makeFirstResponder(next)
        next.performClick(nil)
    }
}

private final class AppearancePreviewButton: SettingsPreviewButton {
    private let mode: UserDefaults.AppearanceMode

    init(mode: UserDefaults.AppearanceMode) {
        self.mode = mode
        super.init(title: mode.displayName)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func drawPreview(in rect: NSRect) {
        for dark in [false, true] {
            if mode == .light && dark || mode == .dark && !dark { continue }
            // System repeats the same corner in two narrow scenes instead of
            // recoloring the left and right sides of one continuous window.
            let scene = mode == .system
                ? NSRect(x: dark ? rect.midX : rect.minX, y: rect.minY,
                         width: rect.width / 2, height: rect.height)
                : rect
            NSGraphicsContext.saveGraphicsState()
            scene.clip()
            NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                // Suggest a desktop rather than a particular editor theme.
                let sky = NSColor(srgbRed: dark ? 0.24 : 0.35, green: dark ? 0.16 : 0.76,
                                  blue: dark ? 0.60 : 0.95, alpha: 1)
                let sea = NSColor(srgbRed: 0.03, green: dark ? 0.08 : 0.32,
                                  blue: dark ? 0.26 : 0.68, alpha: 1)
                NSGradient(starting: sky, ending: sea)!.draw(in: scene, angle: 55)

                let highlight = NSColor(srgbRed: dark ? 0.35 : 0.52, green: dark ? 0.39 : 0.88,
                                        blue: 1, alpha: 1)
                let foldGradient = NSGradient(colors: [sea, sky, highlight, sea])!
                for offset in [-18.0, 5.0, 28.0] {
                    let fold = NSBezierPath()
                    fold.move(to: NSPoint(x: scene.minX - 20, y: scene.maxY + offset))
                    fold.curve(to: NSPoint(x: scene.maxX + 20, y: scene.minY - 24 + offset),
                               controlPoint1: NSPoint(x: scene.minX + 5, y: scene.minY + 12 + offset),
                               controlPoint2: NSPoint(x: scene.maxX - 5, y: scene.maxY - 12 + offset))
                    fold.line(to: NSPoint(x: scene.maxX + 20, y: scene.minY - 9 + offset))
                    fold.curve(to: NSPoint(x: scene.minX - 20, y: scene.maxY + 23 + offset),
                               controlPoint1: NSPoint(x: scene.maxX - 2, y: scene.maxY + 8 + offset),
                               controlPoint2: NSPoint(x: scene.minX + 10, y: scene.minY + 28 + offset))
                    fold.close()
                    foldGradient.draw(in: fold, angle: -55)
                    highlight.withAlphaComponent(0.3).setStroke()
                    fold.lineWidth = 0.5
                    fold.stroke()
                }

                let menu = NSRect(x: scene.minX + 3, y: scene.minY + 3,
                                  width: 53, height: 14)
                let menuPath = NSBezierPath(roundedRect: menu, xRadius: 4, yRadius: 4)
                let glass = NSColor(srgbRed: dark ? 0.09 : 0.66, green: dark ? 0.12 : 0.81,
                                    blue: dark ? 0.35 : 0.92, alpha: 0.95)
                NSGraphicsContext.saveGraphicsState()
                let notificationShadow = NSShadow()
                notificationShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
                notificationShadow.shadowBlurRadius = 3
                notificationShadow.shadowOffset = NSSize(width: 0, height: -1)
                notificationShadow.set()
                glass.setFill()
                menuPath.fill()
                NSGraphicsContext.restoreGraphicsState()
                NSGradient(starting: glass.blended(withFraction: 0.12, of: .white)!, ending: glass)!
                    .draw(in: menuPath, angle: 90)
                NSColor.white.withAlphaComponent(dark ? 0.15 : 0.3).setStroke()
                menuPath.lineWidth = 0.5
                menuPath.stroke()

                let miniature = NSRect(x: scene.minX + (mode == .system ? 7 : 22), y: scene.minY + 28,
                                       width: 100, height: 50)
                let cornerRadius = (scene.maxY - miniature.minY) / 2
                let windowPath = NSBezierPath(roundedRect: miniature, xRadius: cornerRadius, yRadius: cornerRadius)
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
                shadow.shadowBlurRadius = 4
                shadow.shadowOffset = NSSize(width: 0, height: -1)
                shadow.set()
                NSColor.textBackgroundColor.setFill()
                windowPath.fill()
                NSGraphicsContext.restoreGraphicsState()
                NSGraphicsContext.saveGraphicsState()
                windowPath.addClip()
                NSColor.windowBackgroundColor.setFill()
                NSRect(x: miniature.minX, y: miniature.minY, width: miniature.width, height: cornerRadius * 2).fill()
                for (index, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                    color.setFill()
                    NSBezierPath(ovalIn: NSRect(x: miniature.minX + cornerRadius - 3.5 + CGFloat(index) * 10,
                                               y: miniature.minY + cornerRadius - 3.5, width: 7, height: 7)).fill()
                }
                NSGraphicsContext.restoreGraphicsState()
                NSColor.separatorColor.setStroke()
                windowPath.stroke()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

private final class ThemePreviewButton: SettingsPreviewButton {
    private let themes: [Theme]
    var appearanceMode: UserDefaults.AppearanceMode = .system {
        didSet { needsDisplay = true }
    }

    init(name: Theme.Name) {
        themes = [NSAppearance.Name.aqua, .darkAqua].map {
            try! Theme(name: name, appearance: NSAppearance(named: $0)!)
        }
        super.init(title: name.displayName)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func drawPreview(in rect: NSRect) {
        for (index, theme) in themes.enumerated() {
            if appearanceMode == .light && index == 1 || appearanceMode == .dark && index == 0 { continue }
            let half = appearanceMode == .system
                ? NSRect(x: rect.minX + CGFloat(index) * rect.width / 2, y: rect.minY,
                         width: rect.width / 2, height: rect.height)
                : rect
            NSGraphicsContext.saveGraphicsState()
            half.clip()
            theme.backgroundColor.setFill()
            half.fill()
            drawMarks(in: half, theme: theme)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func drawMarks(in rect: NSRect, theme: Theme) {
        func color(_ token: Token.TokenType) -> NSColor {
            theme[token]?.foregroundColor ?? theme.foregroundColor
        }

        let lines: [[(CGFloat, NSColor)]] = [
            [(65, color(.comment))],
            [(12, color(.keyword)), (22, color(.function)), (18, theme.foregroundColor)],
            [(6, .clear), (20, color(.keyword)), (22, theme.foregroundColor)],
            [(14, .clear), (42, color(.string)), (3, theme.foregroundColor)],
            [(6, .clear), (24, color(.keyword)), (8, color(.number))],
            [(5, theme.foregroundColor)],
        ]
        let scale = (rect.width - 16) / 82
        for (index, segments) in lines.enumerated() {
            let y = rect.minY + 9 + CGFloat(index) * 6
            theme.lineNumberColor.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX + 4, y: y, width: 2, height: 2.5), xRadius: 1, yRadius: 1).fill()
            var x = rect.minX + 9
            for (width, color) in segments {
                color.setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width * scale, height: 2.5), xRadius: 1, yRadius: 1).fill()
                x += (width + 3) * scale
            }
        }
    }
}
