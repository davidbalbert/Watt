//
//  TextDocumentViewController.swift
//  Watt
//
//  Created by David Albert on 4/29/23.
//

import Cocoa

class TextDocumentViewController: DocumentViewController {
    var buffer: Buffer
    private var appearanceObservation: NSKeyValueObservation?
    private var appliedTheme: Theme.Name?
    private var appliedDarkAppearance: Bool?
    
    init(document: Document, buffer: Buffer) {
        self.buffer = buffer
        super.init(nibName: nil, bundle: nil)
        self.document = document
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func loadView() {
        super.loadView()
        let scrollView = TextView.scrollableTextView()
        let textView = scrollView.documentView as! TextView
        textView.buffer = buffer
        textView.document = document
        textView.textContainerInset = NSEdgeInsets(top: 5, left: 0, bottom: 5, right: 0)
        view = scrollView
        NotificationCenter.default.addObserver(self, selector: #selector(settingsDidChange(_:)),
                                               name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
        appearanceObservation = textView.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.applySettings()
            }
        }
    }

    // UserDefaults can post on a background thread, but editor views must update on main.
    @objc private nonisolated func settingsDidChange(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { applySettings() }
        } else {
            Task { @MainActor [weak self] in self?.applySettings() }
        }
    }

    private func applySettings() {
        guard let textView = (view as? NSScrollView)?.documentView as? TextView else { return }
        let defaults = UserDefaults.standard
        let font = defaults.editorFont
        if textView.font != font { textView.font = font }
        textView.insertionPointStyle = defaults.insertionPointStyle
        let themeName = defaults.editorTheme
        let dark = textView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if appliedTheme != themeName || appliedDarkAppearance != dark {
            appliedTheme = themeName
            appliedDarkAppearance = dark
            textView.theme = try! Theme(name: themeName, appearance: textView.effectiveAppearance)
            guard let editor else { return }
            for pane in editor.panes.values where pane.documentViewController === self { pane.updateSelectedTabChrome() }
        }
    }
}
