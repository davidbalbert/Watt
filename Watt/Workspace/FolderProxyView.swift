//
//  FolderProxyView.swift
//  Watt
//
//  Created by David Albert on 12/9/26.
//

import Cocoa

// The folder half of a workspace window's title ("📁 Watt /"), shown in front of the
// system's document title while a file is open (see Window.titlePrefixView).
//
// The icon is a second copy of NSThemeDocumentButton, the private class AppKit uses for
// a window's proxy icon, pointed at the folder. So it draws, drags, dims, and shows the
// path menu on Command-click exactly like the file's proxy icon next to it.
class FolderProxyView: NSView {
    private static let setRepresentedURL = NSSelectorFromString("setRepresentedURL:")

    var url: URL {
        didSet {
            updateURL()
        }
    }

    private let proxyButton: NSButton
    private let nameField = NSTextField(labelWithString: "")
    private let separatorField = NSTextField(labelWithString: "/")
    private var keyObservations: [NSObjectProtocol] = []

    // Returns nil if AppKit's proxy button isn't available.
    init?(url: URL) {
        guard let proxyButton = NSWindow.standardWindowButton(.documentIconButton, for: .titled),
              proxyButton.responds(to: Self.setRepresentedURL) else {
            return nil
        }
        self.url = url
        self.proxyButton = proxyButton
        super.init(frame: .zero)

        nameField.font = .titleBarFont(ofSize: 0)
        separatorField.font = .titleBarFont(ofSize: 0)

        for view in [proxyButton, nameField, separatorField] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        // Like AppKit's title, the name sits 1pt lower than the icon.
        NSLayoutConstraint.activate([
            proxyButton.widthAnchor.constraint(equalToConstant: proxyButton.frame.width),
            proxyButton.heightAnchor.constraint(equalToConstant: proxyButton.frame.height),
            proxyButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            proxyButton.topAnchor.constraint(equalTo: topAnchor),
            nameField.leadingAnchor.constraint(equalTo: proxyButton.trailingAnchor, constant: 4),
            nameField.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            nameField.bottomAnchor.constraint(equalTo: bottomAnchor),
            separatorField.leadingAnchor.constraint(equalTo: nameField.trailingAnchor, constant: 8),
            separatorField.firstBaselineAnchor.constraint(equalTo: nameField.firstBaselineAnchor),
            // Space before the file's proxy icon.
            separatorField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
        updateURL()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateURL() {
        proxyButton.perform(Self.setRepresentedURL, with: url)
        nameField.stringValue = FileManager.default.displayName(atPath: url.path(percentEncoded: false))
        frame.size = fittingSize
    }

    // The proxy button dims itself when the window isn't key. Match it. In full screen,
    // the title bar is in a separate window that's never key, so check whether the key
    // window's title bar is the one we're in.
    private func updateColors(for keyWindow: NSWindow?) {
        let isKey = window != nil && keyWindow?.standardWindowButton(.closeButton)?.window === window
        nameField.textColor = isKey ? .secondaryLabelColor : .tertiaryLabelColor
        separatorField.textColor = isKey ? .tertiaryLabelColor : .quaternaryLabelColor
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
            keyObservations.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated { [changedWindow = notification.object as? NSWindow] in
                    // NSApp.keyWindow can still be nil during didBecomeKeyNotification.
                    let keyWindow = name == NSWindow.didBecomeKeyNotification ? changedWindow : NSApp.keyWindow
                    self?.updateColors(for: keyWindow)
                }
            })
        }
        updateColors(for: NSApp.keyWindow)
    }
}
