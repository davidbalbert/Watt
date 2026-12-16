import Cocoa
import DocumentKit

extension DocumentScope where D == Document {
    @MainActor mutating func presentedItemDidChange() async {
        let failure: Error? = await performActivity { activity in
            activity.performAsynchronousFileAccess { fileAccess in
                guard let fileURL = fileAccess.fileURL, let fileType = fileAccess.fileType else {
                    return fileAccess.finish(returning: nil)
                }

                // Coordinate off the main thread, but keep the accessor alive through revert.
                // AppKit runs the continuation even when Save blocks the main thread.
                let intent = NSFileAccessIntent.readingIntent(with: fileURL, options: .withoutChanges)
                let coordinator = NSFileCoordinator(filePresenter: fileAccess.document)
                coordinator.coordinate(with: [intent], queue: OperationQueue(), byAccessor: fileAccess.makeCallback { error, work in
                    let reloaded = DispatchSemaphore(value: 0)
                    work.continueAsynchronousWorkOnMainThread { fileAccess in
                        do {
                            if let error { throw error }
                            var url = intent.url
                            url.removeCachedResourceValue(forKey: .contentModificationDateKey)
                            if let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                               let previous = fileAccess.fileModificationDate, date != previous {
                                try fileAccess.document.revert(toContentsOf: url, ofType: fileType)
                            }
                            reloaded.signal()
                            fileAccess.finish(returning: nil)
                        } catch {
                            reloaded.signal()
                            fileAccess.finish(returning: error)
                        }
                    }
                    reloaded.wait()
                })
            }
        }
        if let failure {
            presentErrorAsSheet(failure)
        }
    }
}
