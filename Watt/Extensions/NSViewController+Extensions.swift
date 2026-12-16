//
//  NSViewController+Extensions.swift
//  Watt
//
//  Created by David Albert on 1/20/24.
//

import Cocoa
@_spi(EntryPoints) import DocumentKit

extension NSViewController {
    func presentErrorAsSheet(_ error: Error) {
        if let document = view.window?.windowController?.document as? BaseDocument {
            var scope = DocumentScope(document)
            scope.presentErrorAsSheet(error)
        } else if let window = view.window {
            presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
        } else {
            presentError(error)
        }
    }
}
