import Cocoa
import DocumentKit

extension DocumentScope where D == Document {
    @MainActor mutating func presentedItemDidChange() async {
        let failure: Error? = await performActivity { activity, finish in
            activity.performAsynchronousFileAccess(completionHandler: finish) { fileAccess, finish in
                guard let fileURL = fileAccess.fileURL, let fileType = fileAccess.fileType else {
                    return finish(fileAccess, nil)
                }

                fileAccess.coordinateReadingItem(at: fileURL, options: .withoutChanges, completionHandler: finish) { access, url in
                    var url = url
                    url.removeCachedResourceValue(forKey: .contentModificationDateKey)
                    if let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                       let previous = access.fileModificationDate, date != previous {
                        try access.document.revert(toContentsOf: url, ofType: fileType)
                    }
                }
            }
        }
        if let failure {
            presentErrorAsSheet(failure)
        }
    }
}
