//
//  TextView+Scrolling.swift
//  Watt
//
//  Created by David Albert on 3/17/24.
//

import Cocoa

extension TextView {
    override class var isCompatibleWithResponsiveScrolling: Bool {
        true
    }

    class func scrollableTextView() -> NSScrollView {
        let textView = Self()

        let clipView = ClipView()
        clipView.delegate = textView

        let scrollView = NSScrollView()
        scrollView.contentView = clipView
        scrollView.hasVerticalScroller = true
        scrollView.documentView = textView

        textView.autoresizingMask = [.width, .height]

        return scrollView
    }

    var scrollView: NSScrollView? {
        if let enclosingScrollView, enclosingScrollView.documentView == self {
            return enclosingScrollView
        }

        return nil
    }

    var scrollOffset: CGPoint {
        guard let scrollView else {
            return .zero
        }

        return scrollView.contentView.bounds.origin
    }

    func scrollIndexToVisible(_ index: Buffer.Index) {
        guard let rect = layoutManager.caretRect(for: index, affinity: index == buffer.endIndex ? .upstream : .downstream) else {
            return
        }

        let viewRect = convertFromTextContainer(rect)
        scrollToVisible(viewRect)
    }

    func scrollIndexToCenter(_ index: Buffer.Index) {
        guard let rect = layoutManager.caretRect(for: index, affinity: index == buffer.endIndex ? .upstream : .downstream) else {
            return
        }

        let viewRect = convertFromTextContainer(rect)
        scrollToCenter(viewRect)
    }

    func scrollToCenter(_ rect: NSRect) {
        let dx = rect.midX - visibleRect.midX
        let dy = rect.midY - visibleRect.midY
        scroll(CGPoint(x: scrollOffset.x + dx, y: scrollOffset.y + dy))
    }

    @objc func viewDidScroll(_ notification: Notification) {
        // Bounds also change during programmatic scrolling, outside live-scroll notifications.
        beginTextInputGeometryChange()
        needsTextLayout = true
        needsSelectionLayout = true
        needsInsertionPointLayout = true
        endTextInputGeometryChange()
    }

    @objc func willStartLiveScroll(_ notification: Notification) {
        beginTextInputGeometryChange()
    }

    @objc func didEndLiveScroll(_ notification: Notification) {
        endTextInputGeometryChange()
    }

    override func viewWillStartLiveResize() {
        beginTextInputGeometryChange()
        super.viewWillStartLiveResize()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        endTextInputGeometryChange()
    }

    func beginTextInputGeometryChange() {
        if textInputGeometryChangeDepth == 0 {
            inputContext?.textInputClientWillStartScrollingOrZooming()
        }
        textInputGeometryChangeDepth += 1
    }

    func endTextInputGeometryChange() {
        inputContext?.invalidateCharacterCoordinates()
        textInputGeometryChangeDepth -= 1
        if textInputGeometryChangeDepth == 0 {
            inputContext?.textInputClientDidEndScrollingOrZooming()
        }
    }
}
