import AppKit

private final class ErrorPresentation {
    let finish: @MainActor (Bool) -> Void

    init(_ finish: @escaping @MainActor (Bool) -> Void) {
        self.finish = finish
    }

    @MainActor @objc static func presented(_ recovered: Bool, contextInfo: UnsafeMutableRawPointer) {
        Unmanaged<ErrorPresentation>.fromOpaque(contextInfo).takeRetainedValue().finish(recovered)
    }
}

extension NSDocument {
    func presentError(_ error: Error, modalFor window: NSWindow, completionHandler: @escaping @MainActor (Bool) -> Void) {
        let presentation = ErrorPresentation(completionHandler)
        presentError(error, modalFor: window, delegate: ErrorPresentation.self,
                     didPresent: #selector(ErrorPresentation.presented(_:contextInfo:)),
                     contextInfo: Unmanaged.passRetained(presentation).toOpaque())
    }
}
