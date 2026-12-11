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
    // title. Workspace windows use it for the folder in "📁 Watt · 📄 main.swift".
    //
    // AppKit has no API for this, so it uses private API: see TitlePrefixFrame below.
    // The document title itself, including its proxy icon, "Edited", the rename popover,
    // and the path menu, is still drawn and run by AppKit.
    //
    // Set it again after changing the view's size to move the title.
    var titlePrefixView: NSView? {
        didSet {
            if oldValue !== titlePrefixView {
                oldValue?.removeFromSuperview()
            }

            guard let frameView = contentView?.superview else {
                return
            }
            if titlePrefixView != nil && !TitlePrefixFrame.isInstalled(in: frameView) {
                titlePrefixView = nil
                return
            }
            TitlePrefixFrame.relayoutTitle(in: frameView)
        }
    }

    override class func frameViewClass(for styleMask: NSWindow.StyleMask) -> AnyClass {
        let frameClass: AnyClass = super.frameViewClass(for: styleMask)
        return TitlePrefixFrame.subclass(of: frameClass) ?? frameClass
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

// Makes room for Window.titlePrefixView by moving AppKit's title over.
//
// The window's frame view (normally a private NSThemeFrame) computes where the title
// goes in -_titlebarTitleRect, and lays out the proxy icon, title, and "Edited" button
// from it. Window's frame views are a runtime subclass that overrides two methods:
//
// - -_titlebarTitleRect: moves the title right by the prefix's width. When the title is
//   leading-aligned (macOS 26 and later), it moves by the full width. When it's centered
//   (before macOS 26), it moves by half, so the prefix and title are centered together.
// - -layout: puts the prefix view in the gap, directly in front of the proxy icon.
//
// Without a prefix view, both overrides do what AppKit does. If any of the private
// methods are missing, subclass(of:) returns nil, and Window.titlePrefixView stays nil.
private enum TitlePrefixFrame {
    typealias RectIMP = @convention(c) (NSView, Selector) -> NSRect
    typealias VoidIMP = @convention(c) (NSView, Selector) -> Void

    static let titleRect = NSSelectorFromString("_titlebarTitleRect")
    static let maxTitleRect = NSSelectorFromString("_maxTitlebarTitleRect")
    static let centeredTitleRect = NSSelectorFromString("_defaultCenteredTitlebarTitleRect")
    static let titleControlRect = NSSelectorFromString("_titleControlRect")
    static let titlePositionChanged = NSSelectorFromString("windowTitlePositionChanged")

    // Frame view class -> our subclass of it.
    @MainActor static var subclasses: [ObjectIdentifier: AnyClass] = [:]

    @MainActor
    static func subclass(of frameClass: AnyClass) -> AnyClass? {
        if let subclass = subclasses[ObjectIdentifier(frameClass)] {
            return subclass
        }
        let subclass: AnyClass? = makeSubclass(of: frameClass)
        subclasses[ObjectIdentifier(frameClass)] = subclass
        return subclass
    }

    @MainActor
    static func isInstalled(in frameView: NSView) -> Bool {
        subclasses.values.contains { frameView.isKind(of: $0) }
    }

    @MainActor
    static func relayoutTitle(in frameView: NSView) {
        if frameView.responds(to: titlePositionChanged) {
            frameView.perform(titlePositionChanged)
        }
        frameView.needsLayout = true
    }

    static func makeSubclass(of frameClass: AnyClass) -> AnyClass? {
        let selectors = [titleRect, maxTitleRect, titleControlRect]
        guard selectors.allSatisfy({ frameClass.instancesRespond(to: $0) }),
              let subclass = objc_allocateClassPair(frameClass, "Watt_TitlePrefix_\(NSStringFromClass(frameClass))", 0) else {
            return nil
        }

        func callRect(_ view: NSView, _ sel: Selector) -> NSRect {
            unsafeBitCast(class_getMethodImplementation(frameClass, sel), to: RectIMP.self)(view, sel)
        }

        // Titles can be leading-aligned starting in macOS 26, which added this method.
        let canLeadAlign = frameClass.instancesRespond(to: centeredTitleRect)

        let titleRectOverride: @convention(block) (NSView) -> NSRect = { frameView in
            var rect = callRect(frameView, titleRect)
            guard let prefix = MainActor.assumeIsolated({ () -> NSView? in
                guard let window = frameView.window as? Window, window.representedURL != nil else { return nil }
                return window.titlePrefixView
            }) else {
                return rect
            }

            let width = prefix.frame.width
            let maxRect = callRect(frameView, maxTitleRect)
            let isCentered = !canLeadAlign || abs(rect.minX - callRect(frameView, centeredTitleRect).minX) < 0.5

            rect.origin.x += isCentered ? (width / 2).rounded() : width
            rect.origin.x = max(rect.minX, maxRect.minX + width)
            rect.size.width = max(0, min(rect.width, maxRect.maxX - rect.minX))
            return rect
        }

        let layoutOverride: @convention(block) (NSView) -> Void = { frameView in
            let layout = #selector(NSView.layout)
            unsafeBitCast(class_getMethodImplementation(frameClass, layout), to: VoidIMP.self)(frameView, layout)

            MainActor.assumeIsolated {
                guard let window = frameView.window as? Window, let prefix = window.titlePrefixView else { return }
                // Untitled tabs have no native proxy to anchor the folder to.
                guard window.representedURL != nil else { prefix.removeFromSuperview(); return }
                guard let proxyIcon = window.standardWindowButton(.documentIconButton),
                      let titlebarView = proxyIcon.superview else {
                    return
                }

                if prefix.superview !== titlebarView {
                    titlebarView.addSubview(prefix)
                }

                // The title bar spans the frame's width, so x carries over from frame view
                // coordinates. We can't convert y: in full screen, the title bar view is in a
                // separate window. So line up with the proxy icon, which is in the title bar view.
                let x = callRect(frameView, titleControlRect).minX - prefix.frame.width
                prefix.frame.origin = NSPoint(x: x, y: proxyIcon.frame.maxY - prefix.frame.height)
            }
        }

        let titleRectMethod = class_getInstanceMethod(frameClass, titleRect)!
        class_addMethod(subclass, titleRect, imp_implementationWithBlock(titleRectOverride), method_getTypeEncoding(titleRectMethod))
        class_addMethod(subclass, #selector(NSView.layout), imp_implementationWithBlock(layoutOverride), "v@:")
        objc_registerClassPair(subclass)
        return subclass
    }
}
