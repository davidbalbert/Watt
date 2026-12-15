//
//  Document.swift
//  Watt
//
//  Created by David Albert on 2/1/24.
//

import Cocoa
import CryptoKit
import UniformTypeIdentifiers
import os

enum DocumentStorage {
    case text(Buffer)
    case generic(URL)
}

class Document: BaseDocument {
    var storage: DocumentStorage?
    var documentViewControllers: [DocumentViewController] = []
    // Shared by window snapshots so an untitled document split across windows
    // restores as one buffer, rather than several independent copies.
    var editorRestorationID = UUID()
    private var restoredVersions: Set<SHA256.Digest> = []

    func restoreContents(_ data: Data, baseDate: Date? = nil, recoveryURL: URL? = nil) {
        guard case .text(let buffer) = storage else { return }
        // Multiple windows can replay the same snapshot. Don't reopen a copy
        // for a version we've already presented.
        let isNew = restoredVersions.insert(SHA256.hash(data: data)).inserted
        if Data(buffer.text) == data {
            if let recoveryURL, autosavedContentsFileURL == nil { autosavedContentsFileURL = recoveryURL }
            return
        }
        guard isNew else { return }

        let text = String(decoding: data, as: UTF8.self)
        // Only replay edits in place if the file is still the revision they were based on.
        let unchanged = fileURL == nil || (baseDate != nil && baseDate == fileModificationDate)
        if unchanged, restoredVersions.count == 1, autosavedContentsFileURL == nil, !isDocumentEdited {
            buffer.replaceContents(with: Rope(text), language: buffer.language)
            updateChangeCount(.changeDone)
        } else {
            // There is no edit revision shared by the two sources. An async
            // autosave can finish after a snapshot of newer text was encoded.
            // Keep the shared buffer and offer the other version for review.
            let copy = Document()
            copy.fileType = fileType ?? UTType.plainText.identifier
            copy.storage = .text(Buffer(text, language: buffer.language))
            copy.displayName = String(localized: "Recovered Copy of \(displayName)")
            if let recoveryURL {
                // Let AppKit clean up this recovery file when the copy closes.
                DocumentController.autosavedDocumentIDs[recoveryURL.path] = copy.editorRestorationID.uuidString
                copy.autosavedContentsFileURL = recoveryURL
            }
            copy.updateChangeCount(.changeDone)
            DocumentController.shared.addDocument(copy)
            copy.makeWindowControllers()
            copy.showWindows()
        }
    }

    override var autosavedContentsFileURL: URL? {
        didSet {
            if let oldValue, oldValue != autosavedContentsFileURL {
                DocumentController.autosavedDocumentIDs.removeValue(forKey: oldValue.path)
            }
            if let url = autosavedContentsFileURL {
                if let value = DocumentController.autosavedDocumentIDs[url.path], let id = UUID(uuidString: value) {
                    editorRestorationID = id
                } else {
                    DocumentController.autosavedDocumentIDs[url.path] = editorRestorationID.uuidString
                }
            }
        }
    }

    // AppKit calls read(from:ofType:) during revert. Reuse the text from the coordinated read.
    private var externalText: Rope?

    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool {
        true
    }

    override class var autosavesInPlace: Bool {
        true
    }

    // See write(to:ofType:) and https://download.developer.apple.com/videos/wwdc_2011__hd/session_107__autosave_and_versions_in_mac_os_x_10.7_lion.m4v
    override func canAsynchronouslyWrite(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType) -> Bool {
        true
    }

    convenience init(type typeName: String) throws {
        // The docs say to call super.init(typeName:), but that's a convenience initializer,
        // so we can't do it. The docs also say that super.init(typeName:) just calls the designated
        // initializer – self.init() – and then sets fileType, so we'll do that here. Hopefully this
        // is good enough.
        self.init()
        fileType = typeName

        let type = UTType(typeName)
        assert(type == .plainText || type!.isSubtype(of: .plainText))
        storage = .text(Buffer())
    }

    private nonisolated func readText(from url: URL) throws -> Rope {
        var encoding: String.Encoding = .utf8
        return try Rope(String(contentsOf: url, usedEncoding: &encoding))
    }

    // When canConcurrentlyReadDocuments(ofType:) returns true, the document is initialized and read
    // on a background thread, and then transfered to the main thread to present UI.
    //
    // Specifically, these are called on a background thread:
    //     NSDocumentController.makeDocument(withContentsOf:ofType:)
    //     NSDocument.init(contentsOf:ofType:)
    //     NSDocument.read(from:ofType:)
    //
    // After which these are called on the main thread:
    //     NSDocument.makeWindowControllers()
    //     NSDocument.showWindows()
    //
    // Source: https://download.developer.apple.com/wwdc_2008/adc_on_itunes__wwdc08_sessions__mac_track__videos_2/425.m4v
    //
    // There's an impedance mismatch – NSDocument is @MainActor, but it's not always run on the main thread.
    // Because read(from:ofType:) is non-isolated, Swift wants us to asyncronously read and write storage.
    // But that's not necessary – NSDocument is always isolated to a single thread, even if it's not the
    // main thread.
    //
    // To get around this, we tell Swift to ignore actor isolation (see MainActor+Extensions.swift).
    //
    // For more, see: https://forums.swift.org/t/unsafe-synchronous-access-to-mainactor-isolated-data-in-nsdocument/70049
    //
    // N.b. read(from:ofType:) can also be called directly on the main thread by revert(toContentsOf:ofType:),
    // which is @MainActor.
    override nonisolated func read(from url: URL, ofType typeName: String) throws {
        try unsafe MainActor.unsafeIgnoreActorIsolation {
            let type = UTType(typeName) ?? .data

            switch (storage, isTextFile(url, typeName)) {
            case let (.text(buffer), true):
                let text = try externalText ?? readText(from: url)
                buffer.replaceContents(with: text, language: type.language ?? .plainText)
            case (.text, false):
                assertionFailure("Switching from text to generic isn't supported yet")
            case (.generic, true):
                assertionFailure("Switching from generic to text isn't supported yet")
            case (.generic, false):
                // TODO: update document view controlllers so the new file is shown
                storage = .generic(url)
            case (nil, true):
                var encoding: String.Encoding = .utf8
                let string = try String(contentsOf: url, usedEncoding: &encoding)
                storage = .text(Buffer(string, language: type.language ?? .plainText))
            case (nil, false):
                storage = .generic(url)
            }
        }
    }

    nonisolated func isTextFile(_ url: URL, _ typeName: String) -> Bool {
        let type = UTType(typeName) ?? .data

        let knownBinary: [UTType] = [
            .compositeContent,
            .image,
            .threeDContent,
            .audiovisualContent,
            .archive,
            .executable,
            .directory,
            .font,
            .aliasFile,
            .bookmark,
            .webArchive,
            .binaryPropertyList,
            .realityFile,
            .arReferenceObject
        ]

        // Adapted from CotEditor
        if knownBinary.contains(where: { type.conforms(to: $0) }) && !type.conforms(to: .svg) && url.pathExtension != ".ts" { // conflict between MPEG-2 streamclip file and TypeScript
            return false
        } else {
            return true
        }
    }

    // Because canAsynchronouslyWrite(to:ofType:for:) returns true, NSDocument usually calls this on a
    // background thread.
    override nonisolated func write(to url: URL, ofType typeName: String) throws {
        let text = unsafe MainActor.unsafeIgnoreActorIsolation {
            if case let .text(buffer) = storage! {
                buffer.text
            } else {
                nil as Rope?
            }
        }

        // After this line, use self only to call thread-safe NSDocument methods.
        unblockUserInteraction()

        if let text {
            try Data(text).write(to: url, options: .atomic)
        }
    }

    override func makeWindowControllers() {
        addWindowController(EditorWindowController())
    }

    override func restoreWindow(withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder, completionHandler: @escaping (NSWindow?, Error?) -> Void) {
        // NSDocument's default reuses its only window even for a different ID.
        // A document can be the focused tab of several independent editor windows.
        let controller = windowControllers.first(where: { $0.isWindowLoaded && $0.window?.identifier == identifier })
            ?? windowControllers.first(where: { !$0.isWindowLoaded })
            ?? EditorWindowController()
        if controller.document !== self { addWindowController(controller) }
        controller.window?.identifier = identifier
        completionHandler(controller.window, nil)
    }

    func makeDocumentViewController() -> DocumentViewController {
        switch storage! {
        case let .text(buffer):
            TextDocumentViewController(buffer: buffer)
        case let .generic(url):
            GenericDocumentViewController(url: url)
        }
    }

    func addDocumentViewController(_ viewController: DocumentViewController) {
        Logger.documentLog.debug("Document.addDocumentViewController")
        if documentViewControllers.contains(viewController) {
            return
        }
        
        viewController.document?.removeDocumentViewController(viewController)
        documentViewControllers.append(viewController)
        viewController.document = self
    }

    func removeDocumentViewController(_ viewController: DocumentViewController) {
        Logger.documentLog.debug("Document.removeDocumentViewController")
        if let index = documentViewControllers.firstIndex(of: viewController) {
            documentViewControllers.remove(at: index)
            viewController.document = nil
        }
    }

    override func shouldCloseWindowController(_ windowController: NSWindowController, delegate: Any?, shouldClose shouldCloseSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        Logger.documentLog.debug("Document.shouldCloseWindowController")
        if let windowController = windowController as? EditorWindowController {
            windowController.shouldClose(delegate: delegate, selector: shouldCloseSelector, context: contextInfo)
        } else {
            super.shouldCloseWindowController(windowController, delegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
        }
    }

    func shouldCloseDocumentViewController(_ viewController: DocumentViewController) async -> Bool {
        Logger.documentLog.debug("Document.shouldCloseDocumentViewController")
        assert(documentViewControllers.contains(viewController))

        if documentViewControllers.count > 1 {
            return true
        }

        return await canClose()
    }

    func canClose() async -> Bool {
        await withCheckedContinuation { continuation in
            canClose(
                withDelegate: self,
                shouldClose: #selector(document(_:shouldClose:contextInfo:)),
                contextInfo: Unmanaged.passRetained(CheckedContinuationReference(continuation)).toOpaque())
        }
    }

    override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        Logger.documentLog.debug("Document.canClose")
        super.canClose(withDelegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
    }

    @objc func document(_ document: Document, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer) {
        let continuation = Unmanaged<CheckedContinuationReference<Bool, Error>>.fromOpaque(contextInfo).takeRetainedValue()
        continuation.resume(returning: shouldClose)
    }

    override nonisolated func presentedItemDidChange() {
        Task { @MainActor in
            // performActivity(withSynchronousWaiting:using:) and performAsynchronousFileAccess(_:) make the reload
            // wait for the document's other activities and file accesses, like an async save.
            performActivity(withSynchronousWaiting: false) { [self] activityDone in
                performAsynchronousFileAccess { [self] fileDone in
                    guard let fileURL, let fileType else {
                        fileDone()
                        activityDone()
                        return
                    }

                    // It's safe to capture these non-Sendable handlers because the background queue
                    // only passes them back to the main thread, where we call each one exactly once.
                    nonisolated(unsafe) let fileDone = fileDone
                    nonisolated(unsafe) let activityDone = activityDone

                    // A save can block the main thread until this activity ends.
                    // continueAsynchronousWorkOnMainThread can run the reload even then.
                    let intent = NSFileAccessIntent.readingIntent(with: fileURL, options: .withoutChanges)
                    NSFileCoordinator(filePresenter: self).coordinate(with: [intent], queue: OperationQueue()) { [self, fileModificationDate] error in
                        let reload = Result<(URL, Rope?)?, Error> {
                            if let error { throw error }
                            var url = intent.url
                            url.removeCachedResourceValue(forKey: .contentModificationDateKey)
                            guard let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                                  let fileModificationDate, date != fileModificationDate else { return nil }
                            guard isTextFile(url, fileType) else { return (url, nil) }
                            return try (url, readText(from: url))
                        }

                        let reloaded = DispatchSemaphore(value: 0)
                        continueAsynchronousWorkOnMainThread { [self] in
                            // AppKit always runs this block on the main thread, but doesn't annotate it @MainActor.
                            MainActor.assumeIsolated {
                                do {
                                    if let (url, text) = try reload.get() {
                                        externalText = text
                                        defer { externalText = nil }
                                        try revert(toContentsOf: url, ofType: fileType)
                                    }

                                    fileDone()
                                    activityDone()
                                } catch {
                                    fileDone()
                                    activityDone()
                                    // Let a save waiting in AppKit's modal loop resume before requesting the sheet activity.
                                    DispatchQueue.main.async { [self] in
                                        performActivity(withSynchronousWaiting: false) { [self] activityDone in
                                            presentErrorAsSheet(error, completion: activityDone)
                                        }
                                    }
                                }
                            }
                            reloaded.signal()
                        }
                        // Returning from this closure ends coordinated access. Without the wait,
                        // another writer could change the file before the main thread finishes the revert.
                        reloaded.wait()
                    }
                }
            }
        }
    }

    override nonisolated func accommodatePresentedItemDeletion() async throws {
        try await super.accommodatePresentedItemDeletion()
        await close()
    }

    override nonisolated func presentedItemDidMove(to newURL: URL) {
        super.presentedItemDidMove(to: newURL)

        Task { @MainActor in
            var relationship: FileManager.URLRelationship = .other
            do {
                try FileManager.default.getRelationship(&relationship, of: .trashDirectory, in: .allDomainsMask, toItemAt: newURL)
            } catch {
                performActivity(withSynchronousWaiting: false) { [self] activityDone in
                    presentErrorAsSheet(error, completion: activityDone)
                }
                return
            }
            
            if relationship == .contains {
                close()
            }
        }
    }

    override func close() {
        for vc in documentViewControllers {
            if let editor = vc.editor, let tab = editor.tabs.first(where: { $0.controller === vc }) {
                editor.remove(tab)
            } else {
                removeDocumentViewController(vc)
            }
        }

        // Closes all of the document's windows and removes the document from its document controller.
        super.close()
    }
}
