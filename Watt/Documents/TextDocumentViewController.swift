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
    
    init(buffer: Buffer) {
        self.buffer = buffer
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func loadView() {
        super.loadView()
        let scrollView = TextView.scrollableTextView()
        let textView = scrollView.documentView as! TextView
        textView.buffer = buffer
        textView.textContainerInset = NSEdgeInsets(top: 5, left: 0, bottom: 5, right: 0)
        view = scrollView
        appearanceObservation = textView.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] textView, _ in
            MainActor.assumeIsolated {
                let dark = textView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                textView.theme = try! Theme(name: dark ? "Default (Dark)" : "Default (Light)", withExtension: "xccolortheme")
                guard let self, let editor = self.editor else { return }
                for pane in editor.panes.values where pane.documentViewController === self { pane.updateSelectedTabChrome() }
            }
        }
    }
}
