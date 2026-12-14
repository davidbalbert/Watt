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
    private final class ErrorPresentation {
        let completionHandler: () -> Void

        init(completionHandler: @escaping () -> Void) {
            self.completionHandler = completionHandler
        }
    }

    // NSDocumentController calls init() on a background thread when a subclass's
    // canConcurrentlyReadDocuments(ofType:) returns true. See Document.read(from:ofType:).
    nonisolated override init() {
        super.init()
    }

    func presentErrorAsSheet(_ error: Error) {
        performActivity(withSynchronousWaiting: false) { [self] activityDone in
            presentErrorAsSheet(error, activityCompletionHandler: activityDone)
        }
    }

    // Continue an existing activity, without starting another one or holding file access.
    func presentErrorAsSheet(_ error: Error, activityCompletionHandler: @escaping () -> Void) {
        if let windowForSheet {
            let presentation = ErrorPresentation(completionHandler: activityCompletionHandler)
            presentError(error, modalFor: windowForSheet, delegate: self,
                         didPresent: #selector(didPresentError(_:contextInfo:)),
                         contextInfo: Unmanaged.passRetained(presentation).toOpaque())
        } else {
            presentError(error)
            activityCompletionHandler()
        }
    }

    @objc private func didPresentError(_ didRecover: Bool, contextInfo: UnsafeMutableRawPointer) {
        let presentation = Unmanaged<ErrorPresentation>.fromOpaque(contextInfo).takeRetainedValue()
        presentation.completionHandler()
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
