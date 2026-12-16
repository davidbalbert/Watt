//
//  BaseDocument.swift
//  Watt
//
//  Created by David Albert on 2/7/24.
//

import Cocoa
import DocumentKit
import os

extension Logger {
    static let documentLog = Logger(type: BaseDocument.self).enabled(false)
}

extension DocumentScope where D: BaseDocument {
    @MainActor mutating func presentErrorAsSheet(_ error: Error) {
        performActivity(withSynchronousWaiting: false) { activity in
            let document = activity.document
            guard let window = document.windowForSheet, window.windowController?.document === document else {
                document.presentError(error)
                return activity.finish()
            }
            activity.presentError(error, modalFor: window) { _, activity in activity.finish() }
        }
    }
}

class BaseDocument: DocumentKit.Document {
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
