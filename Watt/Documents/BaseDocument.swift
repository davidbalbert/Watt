//
//  BaseDocument.swift
//  Watt
//
//  Created by David Albert on 2/7/24.
//

import Cocoa
import os

extension Logger {
    static let documentLog = Logger(type: BaseDocument.self).enabled(false)
}

class BaseDocument: NSDocument {
    // NSDocumentController calls init() on a background thread when a subclass's
    // canConcurrentlyReadDocuments(ofType:) returns true. See Document.read(from:ofType:).
    nonisolated override init() {
        super.init()
    }

    // The caller owns the activity. Completion runs after presentation finishes.
    func presentErrorAsSheet(_ error: Error, completion: @escaping () -> Void) {
        if let windowForSheet {
            presentError(error, modalFor: windowForSheet) { _ in completion() }
        } else {
            presentError(error)
            completion()
        }
    }

    override func close() {
        Logger.documentLog.debug("\(self.className).close")
        super.close()
    }

    override func addWindowController(_ windowController: NSWindowController) {
        Logger.documentLog.debug("\(self.className).addWindowController")
        super.addWindowController(windowController)
    }

    override func removeWindowController(_ windowController: NSWindowController) {
        Logger.documentLog.debug("\(self.className).removeWindowController")
        super.removeWindowController(windowController)
    }
}
