//
//  DocumentController.swift
//  Watt
//
//  Created by David Albert on 2/1/24.
//

import Cocoa
import UniformTypeIdentifiers

class DocumentController: NSDocumentController {
    enum RestorationKeys {
        static let substituteDocumentURL = "substituteDocumentURL"
    }
    // AppKit can assign an untitled document's autosave URL after encoding the
    // window snapshot. Persist the link at that point, not in the snapshot.
    static var autosavedDocumentIDs: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "editorAutosavedDocumentIDs") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "editorAutosavedDocumentIDs") }
    }
    var skipNoteNextRecentDocument: Bool = false

    override func beginOpenPanel(_ openPanel: NSOpenPanel, forTypes inTypes: [String]?, completionHandler: @escaping (Int) -> Void) {
        openPanel.canChooseDirectories = true
        super.beginOpenPanel(openPanel, forTypes: inTypes, completionHandler: completionHandler)
    }

    override func noteNewRecentDocument(_ document: NSDocument) {
        if skipNoteNextRecentDocument {
            skipNoteNextRecentDocument = false
            return
        }
        super.noteNewRecentDocument(document)
    }

    override static func restoreWindow(withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder, completionHandler: @escaping (NSWindow?, Error?) -> Void) {
        guard let folder = state.decodeObject(of: NSURL.self, forKey: RestorationKeys.substituteDocumentURL) as? URL else {
            super.restoreWindow(withIdentifier: identifier, state: state, completionHandler: completionHandler)
            return
        }
        // Route the window itself through its folder, even if AppKit has already
        // reopened the focused document. In that case reopenDocument isn't called.
        Task { @MainActor in
            do {
                let document = try await shared.openDocument(withContentsOf: folder, display: false).0
                document.restoreWindow(withIdentifier: identifier, state: state, completionHandler: completionHandler)
            } catch { completionHandler(nil, error) }
        }
    }

    override func openDocument(withContentsOf url: URL, display displayDocument: Bool, completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void) {
        super.openDocument(withContentsOf: url, display: displayDocument) { document, displayDocument, error in
            if error != nil {
                // If the open fails, noteNewRecentDocument doesn't get called, so reset it here
                self.skipNoteNextRecentDocument = false
            }

            completionHandler(document, displayDocument, error)
        }
    }

    override func reopenDocument(for urlOrNil: URL?, withContentsOf contentsURL: URL, display displayDocument: Bool, completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void) {
        guard urlOrNil == nil, let value = Self.autosavedDocumentIDs[contentsURL.path], let id = UUID(uuidString: value) else {
            super.reopenDocument(for: urlOrNil, withContentsOf: contentsURL, display: displayDocument, completionHandler: completionHandler)
            return
        }
        // Our window snapshots restore these views. AppKit must recover the
        // document without also creating a standalone window for the draft.
        if let document = documents.compactMap({ $0 as? Document }).first(where: { $0.editorRestorationID == id }) {
            completionHandler(document, true, nil)
        } else {
            super.reopenDocument(for: nil, withContentsOf: contentsURL, display: false) { document, _, error in
                (document as? Document)?.editorRestorationID = id
                // AppKit's draft recovery calls makeWindowControllers itself when
                // alreadyOpen is false, even when display was false above.
                completionHandler(document, document != nil, error)
            }
        }
    }
}
