//
//  Window.swift
//  Watt
//
//  Created by David Albert on 2/5/24.
//

import Cocoa
import os

class Window: NSWindow {
    // A view shown in the title bar directly in front of the document's proxy icon and
    // title. Workspace windows use it for the folder in "📁 Watt / 📄 main.swift".
    //
    // AppKit has no API for this, so it uses private API: see TitlePrefixFrame.m.
    @objc var titlePrefixView: NSView? {
        didSet {
            if oldValue !== titlePrefixView {
                oldValue?.removeFromSuperview()
            }

            guard let frameView = contentView?.superview else {
                return
            }
            if titlePrefixView != nil {
                guard let prefixFrameClass = NSClassFromString("TitlePrefixFrame"), frameView.isKind(of: prefixFrameClass) else {
                    titlePrefixView = nil
                    return
                }
            }
            let titlePositionChanged = NSSelectorFromString("windowTitlePositionChanged")
            // Borderless windows use NSNextStepFrame, which has no title-position method.
            if frameView.responds(to: titlePositionChanged) {
                frameView.perform(titlePositionChanged)
            }
            frameView.needsLayout = true
        }
    }

    override class func frameViewClass(for styleMask: NSWindow.StyleMask) -> AnyClass {
        let frameClass: AnyClass = super.frameViewClass(for: styleMask)
        return TitlePrefixFrameClass(frameClass) ?? frameClass
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if accepted, let view = responder as? NSView,
           let editor = (windowController as? EditorWindowController)?.editor,
           let pane = editor.panes.values.first(where: { view.isDescendant(of: $0.view) }) {
            editor.focus(pane, makeFirstResponder: false)
        }
        return accepted
    }

    override func performClose(_ sender: Any?) {
        Logger.documentLog.debug("Window.performClose")
        super.performClose(sender)
    }

    override func close() {
        Logger.documentLog.debug("Window.close")
        super.close()
    }
}
