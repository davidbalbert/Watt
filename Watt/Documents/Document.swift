//
//  Document.swift
//  Watt
//
//  Created by David Albert on 2/1/24.
//

import Cocoa
import UniformTypeIdentifiers
import os

enum DocumentStorage {
    case text(Buffer)
    case generic(URL)
}

class Document: BaseDocument {
    var storage: DocumentStorage?
    var documentViewControllers: [DocumentViewController] = []

    // Autosaving clears NSDocument's public dirty flags, but not changes since
    // explicit Save. A generation distinguishes a new edit after undoing past Save
    // from a redo back to that Save's baseline.
    private var explicitChangeGeneration = 0
    private var explicitChangeCount = 0
    var hasChangesSinceExplicitSave: Bool {
        explicitChangeGeneration != 0 || explicitChangeCount != 0
    }

    private final class ChangeCountToken: NSObject {
        let appKitToken: Any
        let generation: Int
        let count: Int

        init(_ appKitToken: Any, generation: Int, count: Int) {
            self.appKitToken = appKitToken
            self.generation = generation
            self.count = count
        }
    }

    private struct ExternalChange {
        let text: Rope
        let needsNotice: Bool
        var backupError: Error?
        var externalBackupError: Error?
    }

    private var isReloadingExternalChange = false
    private var externalChange: ExternalChange?
    private var backupBeforeWriting: (text: Rope, error: Error?)?

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        switch NSDocument.ChangeType(rawValue: change.rawValue & ~NSDocument.ChangeType.changeDiscardable.rawValue) {
        case .changeDone:
            if explicitChangeCount < 0 { explicitChangeGeneration += 1 }
            explicitChangeCount += 1
        case .changeRedone:
            explicitChangeCount += 1
        case .changeUndone:
            explicitChangeCount -= 1
        case .changeCleared:
            explicitChangeGeneration = 0
            explicitChangeCount = 0
        default:
            break
        }
        super.updateChangeCount(change)
    }

    override func changeCountToken(for saveOperation: NSDocument.SaveOperationType) -> Any {
        ChangeCountToken(super.changeCountToken(for: saveOperation),
                         generation: explicitChangeGeneration, count: explicitChangeCount)
    }

    override func updateChangeCount(withToken changeCountToken: Any, for saveOperation: NSDocument.SaveOperationType) {
        let token = changeCountToken as! ChangeCountToken
        if saveOperation == .saveOperation || saveOperation == .saveAsOperation {
            explicitChangeGeneration -= token.generation
            explicitChangeCount -= token.count
        }
        super.updateChangeCount(withToken: token.appKitToken, for: saveOperation)
    }

    override var windowForSheet: NSWindow? {
        // AppKit returns the first window controller's window, even when another
        // window of this document is key or was brought to the front more recently.
        NSApp.orderedWindows.first { window in
            windowControllers.contains { $0.window === window }
        } ?? super.windowForSheet
    }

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
                var encoding: String.Encoding = .utf8
                let string = try String(contentsOf: url, usedEncoding: &encoding)
                if isReloadingExternalChange {
                    var change = ExternalChange(text: buffer.text, needsNotice: hasChangesSinceExplicitSave)
                    if buffer.text != Rope(string) {
                        if let backupBeforeWriting, backupBeforeWriting.text == buffer.text {
                            change.backupError = backupBeforeWriting.error
                        } else {
                            do { try preserveVersion(of: buffer.text, at: url) }
                            catch { change.backupError = error }
                        }
                        do { try preserveVersion(of: Rope(string), at: url) }
                        catch { change.externalBackupError = error }
                    }
                    externalChange = change
                    backupBeforeWriting = nil
                }
                buffer.replaceContents(with: string, language: type.language ?? .plainText)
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
        switch storage! {
        case let .text(buffer):
            let windowController = TextDocumentWindowController(buffer: buffer)
            addWindowController(windowController)
        case let .generic(url):
            let windowController = GenericDocumentWindowController(url: url)
            addWindowController(windowController)
        }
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
        super.shouldCloseWindowController(windowController, delegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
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

    override nonisolated func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        // Own the write relinquishment so both coordinated and uncoordinated writes
        // use the reload below, rather than AppKit's separate preserving-first revert.
        // File access, not an activity, must wait for the writer: a sheet must never
        // prevent another process from accessing the file.
        performAsynchronousFileAccess { [self] fileDone in
            // AppKit permits completing file access from the writer's thread.
            nonisolated(unsafe) let fileDone = fileDone
            continueAsynchronousWorkOnMainThread { [self] in
                MainActor.assumeIsolated {
                    if let fileURL, case let .text(buffer) = storage {
                        var error: Error?
                        do { try preserveVersion(of: buffer.text, at: fileURL) }
                        catch let backupError { error = backupError }
                        // Preserve even an autosaved buffer before the writer runs.
                        // Its text can no longer be recovered from disk afterward.
                        backupBeforeWriting = (buffer.text, error)
                    }
                    writer { fileDone() }
                }
            }
        }
    }

    func preserveVersion(of text: Rope, at url: URL) throws {
        let directory = NSFileVersion.temporaryDirectoryURLForNewVersionOfItem(at: url)
        defer { try? FileManager.default.removeItem(at: directory) }
        let contents = directory.appendingPathComponent(url.lastPathComponent)
        do {
            try Data(text).write(to: contents, options: .atomic)
            try NSFileVersion.addOfItem(at: url, withContentsOf: contents, options: .byMoving)
        } catch {
            Logger(type: Document.self).error("Couldn't preserve document version: \(String(reflecting: error as NSError), privacy: .private)")
            throw error
        }
    }

    override nonisolated func presentedItemDidChange() {
        // Keep AppKit's metadata refresh. All content reloads use the same path.
        super.presentedItemDidChange()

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

                    // Release the reload before requesting a separate sheet activity.
                    // Deferring that request lets a synchronous save waiting in AppKit resume.
                    let finish: @MainActor (Error?) -> Void = { [self] error in
                        let change = externalChange
                        externalChange = nil
                        fileDone()
                        activityDone()
                        if let error {
                            DispatchQueue.main.async { [self] in
                                performActivity(withSynchronousWaiting: false) { [self] activityDone in
                                    presentErrorAsSheet(error, completion: activityDone)
                                }
                            }
                        } else if let change, change.needsNotice {
                            DispatchQueue.main.async { [self] in
                                performActivity(withSynchronousWaiting: false) { [self] noticeDone in
                                    presentExternalChangeNotice(change, activityCompletionHandler: noticeDone)
                                }
                            }
                        }
                    }

                    // A save can block the main thread until this activity ends.
                    // continueAsynchronousWorkOnMainThread can run the reload even then.
                    // Adding both versions needs write access, even though the
                    // document's file itself is only read.
                    let intent = NSFileAccessIntent.writingIntent(with: fileURL, options: [])
                    NSFileCoordinator(filePresenter: self).coordinate(with: [intent], queue: OperationQueue()) { [self] error in
                        let reloaded = DispatchSemaphore(value: 0)
                        continueAsynchronousWorkOnMainThread { [self] in
                            // AppKit always runs this block on the main thread, but doesn't annotate it @MainActor.
                            MainActor.assumeIsolated {
                                do {
                                    if let error {
                                        throw error
                                    }

                                    var url = intent.url
                                    url.removeCachedResourceValue(forKey: .contentModificationDateKey)
                                    if let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                                       let fileModificationDate, date != fileModificationDate {
                                        isReloadingExternalChange = true
                                        defer { isReloadingExternalChange = false }
                                        try revert(toContentsOf: url, ofType: fileType)
                                    }

                                    finish(nil)
                                } catch {
                                    finish(error)
                                }
                            }
                            reloaded.signal()
                        }
                        // Returning from this closure ends coordinated access. Without the wait,
                        // another writer could change the file before the main thread reads it.
                        reloaded.wait()
                    }
                }
            }
        }
    }

    private func presentExternalChangeNotice(_ change: ExternalChange, activityCompletionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = "“\(displayName ?? "Untitled")” was changed by another application."
        alert.informativeText = ""
        // NSAlert orders buttons by priority: right to left horizontally, or top
        // to bottom vertically. AppKit chooses the arrangement.
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Restore My Changes")
        if let error = change.backupError {
            alert.alertStyle = .critical
            alert.informativeText = "Your changes couldn’t be backed up to disk."
            if let error = error as? CocoaError, error.code == .fileWriteOutOfSpace {
                alert.informativeText += "\n\n\(error.localizedDescription)"
            }
            alert.informativeText += "\n\nYou can still restore your changes now."
        } else if let error = change.externalBackupError {
            alert.alertStyle = .critical
            alert.informativeText = "The other application’s changes couldn’t be backed up to disk."
            if let error = error as? CocoaError, error.code == .fileWriteOutOfSpace {
                alert.informativeText += "\n\n\(error.localizedDescription)"
            }
        } else {
            alert.addButton(withTitle: "Show Versions…")
        }

        let complete: (NSApplication.ModalResponse) -> Void = { [self] response in
            switch response {
            case .alertSecondButtonReturn:
                restoreExternalChanges(change.text)
                activityCompletionHandler()
            case .alertThirdButtonReturn:
                // The Versions browser starts its own activity. Start it only after
                // the notice's activity ends, so its synchronous wait cannot deadlock.
                activityCompletionHandler()
                DispatchQueue.main.async { self.browseVersions(nil) }
            default:
                activityCompletionHandler()
            }
        }
        if let windowForSheet {
            alert.beginSheetModal(for: windowForSheet, completionHandler: complete)
        } else {
            complete(alert.runModal())
        }
    }

    private func restoreExternalChanges(_ text: Rope) {
        guard case let .text(buffer) = storage else { return }
        let previous = buffer.text
        undoManager?.beginUndoGrouping()
        buffer.replaceSubrange(buffer.documentRange, with: String(text))
        undoManager?.registerUndo(withTarget: self) { document in
            document.restoreExternalChanges(previous)
        }
        undoManager?.setActionName("Restore My Changes")
        undoManager?.endUndoGrouping()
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
        var didCloseTab = false
        for vc in documentViewControllers {
            removeDocumentViewController(vc)
            if let wc = vc.view.window?.windowController as? WorkspaceWindowController {
                wc.closeDocumentViewController(vc)
                didCloseTab = true
            }
        }

        if didCloseTab {
            (DocumentController.shared as! DocumentController).skipNoteNextRecentDocument = true
        }

        // Closes all of the document's windows and removes the document from its document controller.
        super.close()
    }
}
