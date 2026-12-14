//
//  TextView+FirstResponder.swift
//  Watt
//
//  Created by David Albert on 11/9/23.
//

import Cocoa

extension TextView {
    override var acceptsFirstResponder: Bool {
        true
    }

    override var canBecomeKeyView: Bool {
        true
    }

    var windowIsKey: Bool {
        window?.isKeyWindow ?? false
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        isFirstResponder = true
        setSelectionNeedsDisplay()
        needsInsertionPointLayout = true
        updateInsertionPointTimer()
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        isFirstResponder = false
        setSelectionNeedsDisplay()
        updateInsertionPointTimer()
        return true
    }

    @objc func windowDidBecomeKey(_ notification: Notification) {
        setSelectionNeedsDisplay()
        updateInsertionPointTimer()
    }

    @objc func windowDidResignKey(_ notification: Notification) {
        setSelectionNeedsDisplay()
        updateInsertionPointTimer()
    }
}
