//
//  WorkspaceFolderDocument.swift
//  Watt
//
//  Created by David Albert on 2/1/24.
//

import Cocoa
import os

class WorkspaceFolderDocument: BaseDocument {
    var workspace: Workspace!

    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool {
        false
    }

    override class var autosavesInPlace: Bool {
        false
    }

    override func makeWindowControllers() {
        addWindowController(WorkspaceWindowController(workspaceDocument: self))
    }

    override func read(from url: URL, ofType typeName: String) throws {
        try MainActor.assumeIsolated {
            workspace = try Workspace(url: url)
        }
    }

    override func write(to url: URL, ofType typeName: String) throws {
        // no-op
    }

    override func shouldCloseWindowController(_ windowController: NSWindowController, delegate: Any?, shouldClose shouldCloseSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        (windowController as! EditorWindowController).shouldClose(delegate: delegate, selector: shouldCloseSelector, context: contextInfo)
    }

    override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        Logger.documentLog.debug("WorkspaceFolderDocument.canClose")
        super.canClose(withDelegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
    }

    override func restoreWindow(withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder, completionHandler: @escaping @Sendable (NSWindow?, Error?) -> Void) {
        super.restoreWindow(withIdentifier: identifier, state: state) { window, error in
            // Workspace window identifier is unique per window to allow for persisting NSOutlineView expanded states
            // for each window. We need to make sure each restored window is using the same identifier from the
            // previous time it was launched.
            //
            // TODO: This is kind of gross. It might be cleaner to roll our own NSOutlineView expanded state tracking
            // that uses NSWindow's restorable state system instead of UserDefaults.
            Task { @MainActor in
                window?.identifier = identifier
                completionHandler(window, error)
            }
        }
    }
}
