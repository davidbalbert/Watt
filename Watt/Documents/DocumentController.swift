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

    private var didFinishRestoringWindows = false
    private var restoringEditors = 0
    private var recoveredDrafts: Set<Document> = []

    @objc func finishRestoringWindows(_ notification: Notification) {
        didFinishRestoringWindows = true
        showUnclaimedDrafts()
    }

    func beginRestoringEditor() { restoringEditors += 1 }

    func finishRestoringEditor() {
        restoringEditors -= 1
        showUnclaimedDrafts()
    }

    private func showUnclaimedDrafts() {
        // AppKit waits for the windows, but Watt still has to replay their tabs.
        guard didFinishRestoringWindows, restoringEditors == 0 else { return }
        let drafts = recoveredDrafts
        recoveredDrafts.removeAll()
        for draft in drafts where documents.contains(draft) && draft.windowControllers.isEmpty && draft.documentViewControllers.isEmpty {
            draft.makeWindowControllers()
            draft.showWindows()
        }
    }

    func setAutosaveMode(_ mode: UserDefaults.AutosaveMode) async {
        let defaults = UserDefaults.standard
        guard defaults.autosaveMode != mode else { return }
        defaults.autosaveMode = mode
        autosavingDelay = mode == .manual ? 0 : 5
        for document in documents.compactMap({ $0 as? Document }) {
            guard defaults.autosaveMode == mode else { break }
            // A previous save may have suspended while this document closed.
            guard documents.contains(document) else { continue }
            document.refreshSavingPolicy()
            guard mode != .manual else { continue }
            do {
                if mode == .inPlace, document.isDocumentEdited, !document.isDraft,
                   let url = document.fileURL, let type = document.fileType {
                    // A recovery autosave can clear hasUnautosavedChanges while
                    // the original still lags. Explicitly write in place here.
                    try await document.save(to: url, ofType: type, for: .autosaveInPlaceOperation)
                } else if document.hasUnautosavedChanges {
                    // Changing the delay doesn't schedule edits made while
                    // periodic saving was off. Protect them immediately.
                    try await document.autosave(withImplicitCancellability: false)
                }
            } catch {
                document.performActivity(withSynchronousWaiting: false) { activityDone in
                    document.presentErrorAsSheet(error, completion: activityDone)
                }
            }
        }
    }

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
        do {
            let document: NSDocument
            if let existing = documents.compactMap({ $0 as? Document }).first(where: { $0.editorRestorationID == id }) {
                let data = try NSFileCoordinator().coordinate(readingItemAt: contentsURL) { url in
                    var encoding: String.Encoding = .utf8
                    return Data(try String(contentsOf: url, usedEncoding: &encoding).utf8)
                }
                document = existing
                existing.restoreContents(data, recoveryURL: contentsURL)
            } else {
                // Register the draft before a window snapshot can restore the same ID.
                document = try NSFileCoordinator().coordinate(readingItemAt: contentsURL) { url in
                    try makeDocument(for: nil, withContentsOf: url, ofType: typeForContents(of: url))
                }
                (document as? Document)?.editorRestorationID = id
                addDocument(document)
                NSFileCoordinator.addFilePresenter(document)
            }

            // AppKit reopens launch recovery records with display: false, then
            // creates windows itself unless we report the document is already open.
            // Only do that ourselves if no restored window or tab claimed the draft.
            if !didFinishRestoringWindows || displayDocument, let draft = document as? Document {
                recoveredDrafts.insert(draft)
            }
            completionHandler(document, true, nil)
            showUnclaimedDrafts()
        } catch {
            completionHandler(nil, false, error)
        }
    }
}
