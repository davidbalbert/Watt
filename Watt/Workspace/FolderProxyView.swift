//
//  FolderProxyView.swift
//  Watt
//
//  Created by David Albert on 12/9/26.
//

import Cocoa

// The folder half of a workspace window's title ("📁 Watt ·"), shown in front of the
// system's document title while a file is open (see Window.titlePrefixView).
//
// The icon is a second copy of NSThemeDocumentButton, the private class AppKit uses for
// a window's proxy icon, pointed at the folder. So it draws, drags, dims, and shows the
// path menu on Command-click exactly like the file's proxy icon next to it.
class FolderProxyView: NSView {
    private static let proxyButtonClass = NSClassFromString("NSThemeDocumentButton") as? NSButton.Type
    private static let setRepresentedURL = NSSelectorFromString("setRepresentedURL:")

    var url: URL? {
        didSet {
            proxyButton.perform(Self.setRepresentedURL, with: url)
            nameField.stringValue = url.map { FileManager.default.displayName(atPath: $0.path(percentEncoded: false)) } ?? ""
            frame.size = fittingSize
        }
    }

    private let proxyButton: NSButton
    private let nameField = NSTextField(labelWithString: "")
    // A middle dot, not a chevron: the file can be any number of folders deep.
    private let separatorField = NSTextField(labelWithString: "·")
    private var keyObservations: [NSObjectProtocol] = []

    // Returns nil if AppKit's proxy button isn't available.
    static func make() -> FolderProxyView? {
        guard let proxyButtonClass, proxyButtonClass.instancesRespond(to: setRepresentedURL) else {
            return nil
        }
        return FolderProxyView(proxyButton: proxyButtonClass.init(frame: NSRect(x: 0, y: 0, width: 16, height: 16)))
    }

    private init(proxyButton: NSButton) {
        self.proxyButton = proxyButton
        super.init(frame: .zero)

        nameField.font = .titleBarFont(ofSize: 0)
        separatorField.font = .titleBarFont(ofSize: 0)
        separatorField.textColor = .tertiaryLabelColor

        // Center the dot's ink, not its line box, on the icons.
        let inkMidY = NSAttributedString(string: separatorField.stringValue, attributes: [.font: separatorField.font!])
            .boundingRect(with: .zero, options: .usesDeviceMetrics).midY

        for view in [proxyButton, nameField, separatorField] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        // Like AppKit's title, the name sits 1pt lower than the icon.
        NSLayoutConstraint.activate([
            proxyButton.widthAnchor.constraint(equalToConstant: 16),
            proxyButton.heightAnchor.constraint(equalToConstant: 16),
            proxyButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            proxyButton.topAnchor.constraint(equalTo: topAnchor),
            nameField.leadingAnchor.constraint(equalTo: proxyButton.trailingAnchor, constant: 4),
            nameField.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            nameField.bottomAnchor.constraint(equalTo: bottomAnchor),
            separatorField.leadingAnchor.constraint(equalTo: nameField.trailingAnchor, constant: 8),
            separatorField.firstBaselineAnchor.constraint(equalTo: proxyButton.centerYAnchor, constant: inkMidY.rounded()),
            // Space before the file's proxy icon.
            separatorField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // The proxy button dims itself when the window isn't key. Match it. In full screen,
    // the title bar is in a separate window that's never key, so check whether the key
    // window's title bar is the one we're in.
    private func updateColors() {
        let isKey = window != nil && NSApp.keyWindow?.standardWindowButton(.closeButton)?.window === window
        nameField.textColor = isKey ? .secondaryLabelColor : .tertiaryLabelColor
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()

        keyObservations.forEach { NotificationCenter.default.removeObserver($0) }
        keyObservations = []

        guard window != nil else {
            return
        }

        let names = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification]
        for name in names {
            keyObservations.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateColors()
                }
            })
        }
        updateColors()
    }
}
