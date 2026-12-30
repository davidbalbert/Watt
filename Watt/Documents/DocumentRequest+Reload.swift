import Cocoa
import DocumentKit

extension DocumentRequest where D == Document {
    @MainActor mutating func presentedItemDidChange() async {
        let failure: Error? = await performActivity { activity, finishActivity in
            activity.performAsynchronousFileAccess(completionHandler: finishActivity) { fileAccess, finishAccess in
                fileAccess.reloadIfNeeded(completionHandler: finishAccess)
            }
        }
        if let failure {
            presentErrorAsSheet(failure)
        }
    }
}

private extension FileAccess where D == Document {
    @MainActor consuming func reloadIfNeeded(
        completionHandler finish: @escaping @once @MainActor (consuming Self, Error?) -> Void
    ) {
        guard let fileURL, let fileType else { return finish(self, nil) }

        let coordinator = NSFileCoordinator(filePresenter: document)
        let intent = NSFileAccessIntent.readingIntent(with: fileURL, options: .withoutChanges)
        let reloaded = DispatchSemaphore(value: 0)
        let reload: @Sendable (Error?) -> Void = makeMainThreadCallback { fileAccess, error in
            let failure: Error?
            do {
                if let error { throw error }
                var url = intent.url
                url.removeCachedResourceValue(forKey: .contentModificationDateKey)
                if let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   let previous = fileAccess.fileModificationDate, date != previous {
                    try fileAccess.document.revert(toContentsOf: url, ofType: fileType)
                }
                failure = nil
            } catch {
                failure = error
            }
            reloaded.signal()
            finish(fileAccess, failure)
        }

        // Keep coordinated access alive through revert, even if Save is waiting on the main thread.
        coordinator.coordinate(with: [intent], queue: OperationQueue()) { error in
            reload(error)
            reloaded.wait()
        }
    }
}
