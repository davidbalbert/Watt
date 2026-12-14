//
//  NSViewController+Extensions.swift
//  Watt
//
//  Created by David Albert on 1/20/24.
//

import Cocoa

extension NSViewController {
    func enqueueErrorPresentation(_ error: Error) {
        if let document = view.window?.windowController?.document as? BaseDocument {
            document.performActivity(withSynchronousWaiting: false) { activityDone in
                document.presentErrorAsSheet(error, completion: activityDone)
            }
        } else if let window = view.window {
            presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
        } else {
            presentError(error)
        }
    }
}
