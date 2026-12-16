import AppKit
public import SyncBridge

// MARK: - Independent requests
/// Create one scope per independent event. Helpers receive the caller's scope
/// or permission; creating a new scope inside a grant can deadlock.
public struct DocumentScope<D: NSDocument>: ~Copyable, ~Escapable {
  let owner: D
  @_spi(EntryPoints) @_lifetime(borrow document)
  public init(_ document: borrowing D) {
    owner = copy document
  }
}

// AppKit accepts copyable blocks. withoutActuallyDeiniting checks for drops;
// take checks for repeats. Only the main actor can take the callback.
@MainActor private final class Callback<Body: ~Copyable> {
  private var body: Body?
  init(_ body: consuming Body) { self.body = consume body }
  func take() -> Body {
    guard let body = body.take() else { preconditionFailure("Repeated callback") }
    return body
  }
}

public struct Activity<D: NSDocument>: ~Copyable, ~Escapable {
  public let document: D
  @_lifetime(borrow document) fileprivate init(_ document: borrowing D) {
    self.document = copy document
  }
}

public struct FileAccess<D: NSDocument>: ~Copyable, ~Escapable {
  public let document: D
  @_lifetime(borrow document) fileprivate init(_ document: borrowing D) {
    self.document = copy document
  }
  public var fileURL: URL? { document.fileURL }
  public var fileType: String? { document.fileType }
  public var fileModificationDate: Date? { document.fileModificationDate }
}

extension DocumentScope {
  @MainActor @_lifetime(self: copy self) public mutating func performActivity(
    withSynchronousWaiting wait: Bool,
    using start: @escaping @once @MainActor (
      consuming Activity<D>, @escaping @once @MainActor (consuming Activity<D>) -> Void
    ) -> Void
  ) {
    let doc = owner
    let callback = withoutActuallyDeiniting(start) { Callback($0) }
    doc.performActivity(withSynchronousWaiting: wait) { done in
      callback.take()(Activity(doc)) { activity in
        precondition(activity.document === doc)
        done()
      }
    }
  }

  @MainActor @_lifetime(self: copy self) public mutating func performActivity<R: Sendable>(
    withSynchronousWaiting wait: Bool = false,
    _ start: @escaping @once @MainActor (
      consuming Activity<D>, @escaping @once @MainActor (consuming Activity<D>, R) -> Void
    ) -> Void
  ) async -> R {
    let doc = owner
    let callback = withoutActuallyDeiniting(start) { Callback($0) }
    return await withCheckedContinuation { result in
      doc.performActivity(withSynchronousWaiting: wait) { done in
        callback.take()(Activity(doc)) { activity, value in
          precondition(activity.document === doc)
          // Release inline during Save's synchronous wait. Let Save unwind before
          // the caller can request another activity (e.g. an error sheet).
          done()
          DispatchQueue.main.async { result.resume(returning: value) }
        }
      }
    }
  }

  @MainActor @_lifetime(self: copy self) public mutating func performAsynchronousFileAccess<R: Sendable>(
    _ start: @escaping @once @MainActor (
      consuming FileAccess<D>, @escaping @once @MainActor (consuming FileAccess<D>, R) -> Void
    ) -> Void
  ) async -> R {
    let doc = owner
    let callback = withoutActuallyDeiniting(start) { Callback($0) }
    return await withCheckedContinuation { result in
      doc.performAsynchronousFileAccess { done in
        callback.take()(FileAccess(doc)) { access, value in
          precondition(access.document === doc)
          done()
          DispatchQueue.main.async { result.resume(returning: value) }
        }
      }
    }
  }

  @_lifetime(self: copy self) public mutating func performSynchronousFileAccess<Value>(
    _ body: (borrowing FileAccess<D>) -> Value
  ) -> Value {
    synchronousAccess(owner, body)
  }
}

extension Activity {
  @MainActor public consuming func performAsynchronousFileAccess<R>(
    completionHandler: @escaping @once @MainActor (consuming Activity<D>, R) -> Void,
    using start: @escaping @once @MainActor (
      consuming FileAccess<D>, @escaping @once @MainActor (consuming FileAccess<D>, R) -> Void
    ) -> Void
  ) {
    let doc = document
    let callback = withoutActuallyDeiniting(start) { Callback($0) }
    let completion = withoutActuallyDeiniting(completionHandler) { Callback($0) }
    doc.performAsynchronousFileAccess { done in
      callback.take()(FileAccess(doc)) { access, value in
        precondition(access.document === doc)
        done()
        completion.take()(Activity(doc), value)
      }
    }
  }

  @MainActor @_lifetime(self: copy self) public mutating func performSynchronousFileAccess<Value>(
    _ body: @MainActor (borrowing FileAccess<D>) -> Value
  ) -> Value {
    synchronousAccess(document, body)
  }
}

extension FileAccess {
  @MainActor public consuming func coordinateReadingItem(
    at url: URL, options: NSFileCoordinator.ReadingOptions,
    completionHandler: @escaping @once @MainActor (consuming Self, Error?) -> Void,
    byAccessor read: @escaping @callable(once) @MainActor (borrowing Self, URL) throws -> Void
  ) {
    let doc = document
    let intent = NSFileAccessIntent.readingIntent(with: url, options: options)
    let coordinator = NSFileCoordinator(filePresenter: doc)
    let finished = DispatchSemaphore(value: 0)
    let finish: @once @MainActor (Error?) -> Void = { error in
      let access = Self(doc)
      let failure: Error?
      do {
        if let error { throw error }
        try read(access, intent.url)
        failure = nil
      } catch {
        failure = error
      }
      finished.signal()
      completionHandler(access, failure)
    }
    let callback = withoutActuallyDeiniting(finish) { Callback($0) }
    coordinator.coordinate(with: [intent], queue: OperationQueue()) { error in
      // Keep coordination alive through the read, even if Save blocks main.
      doc.continueAsynchronousWorkOnMainThread {
        MainActor.assumeIsolated { callback.take()(error) }
      }
      finished.wait()
    }
  }
}

private func synchronousAccess<D: NSDocument, Value>(
  _ doc: D, _ body: (borrowing FileAccess<D>) -> Value
) -> Value {
  var result: Value?
  // The Objective-C bridge clears its capture before this dynamic extent ends.
  withoutActuallyEscaping(body) { invoke in
    PerformSynchronousFileAccess(doc) { result = invoke(FileAccess(doc)) }
  }
  return result!
}

// MARK: - Explicit recursive entry
extension Activity {
  // For synchronous AppKit calls that may themselves request an activity.
  @MainActor @_lifetime(self: copy self) public mutating func continueActivity(_ body: () -> Void) {
    document.continueActivity(body)
  }
  // Consider a consuming overload if a child activity must outlive this call.
}

// MARK: - AppKit adapters
private extension NSDocument {
  func owns(_ window: NSWindow) -> Bool {
    window.windowController?.document as? NSDocument === self
  }
}

@objc(DKDocument)
open class Document: BridgeDocument {
  fileprivate var presentation: Sheet?
  public nonisolated override init() { super.init() }

  @available(*, unavailable, message: "Use DocumentScope.performActivity")
  public final override func performActivity(
    withSynchronousWaiting wait: Bool, using body: @escaping (@escaping () -> Void) -> Void
  ) {
    super.performActivity(withSynchronousWaiting: wait, using: body)
  }
  @available(*, unavailable, message: "Use an activity")
  public final override func continueActivity(_ body: () -> Void) { super.continueActivity(body) }
  @available(*, unavailable, message: "Use DocumentScope or an activity")
  public nonisolated final override func performAsynchronousFileAccess(
    _ body: @escaping (@escaping () -> Void) -> Void
  ) {
    super.performAsynchronousFileAccess(body)
  }

  public typealias WriteAccess = FileAccess<Document>

  // AppKit already holds file access on the standard save path. Don't reacquire it.
  @available(*, unavailable, message: "Override write(to:ofType:using:) instead")
  public nonisolated final override func write(to url: URL, ofType type: String) throws {
    try write(to: url, ofType: type, using: WriteAccess(self))
  }
  open nonisolated func write(
    to url: URL, ofType type: String,
    using fileAccess: borrowing WriteAccess
  ) throws {
    precondition(self === fileAccess.document)
    return try super.write(to: url, ofType: type)
  }
}

// MARK: - Document sheets
// A critical alert shares the underlying activity. Window closure can dismiss
// the sheets in either order, so only return the activity after both callbacks.
@MainActor fileprivate final class Sheet {
  weak var window: NSWindow?
  weak var attached: NSWindow?
  var interrupted = false
  var deferred: (() -> Void)?

  init(_ window: NSWindow) { self.window = window }

  func dismiss(_ completion: @escaping () -> Void) {
    if interrupted { deferred = completion } else { completion() }
  }
}

private final class ErrorPresentation {
  let finish: @MainActor (Bool) -> Void
  init(_ finish: @escaping @MainActor (Bool) -> Void) { self.finish = finish }
  @MainActor @objc static func presented(_ recovered: Bool, contextInfo: UnsafeMutableRawPointer) {
    Unmanaged<ErrorPresentation>.fromOpaque(contextInfo).takeRetainedValue().finish(recovered)
  }
}

extension Activity {
  @MainActor public consuming func presentError(
    _ error: Error, modalFor window: NSWindow,
    completionHandler: @escaping @once @MainActor (consuming Self, Bool) -> Void
  ) {
    let doc = document
    precondition(doc.owns(window), "The window must belong to the activity's document")
    let completion = withoutActuallyDeiniting(completionHandler) { Callback($0) }
    let sheet = Sheet(window)
    let presentation = ErrorPresentation { recovered in
      (doc as? Document)?.presentation = nil
      sheet.dismiss { completion.take()(Self(doc), recovered) }
    }
    let previous = window.attachedSheet
    doc.presentError(
      error, modalFor: window, delegate: ErrorPresentation.self,
      didPresent: #selector(ErrorPresentation.presented(_:contextInfo:)),
      contextInfo: Unmanaged.passRetained(presentation).toOpaque())
    if previous == nil, let attached = window.attachedSheet {
      sheet.attached = attached
      (doc as? Document)?.presentation = sheet
    }
  }
}

public final class Alert: NSAlert {
  public typealias Response = NSApplication.ModalResponse
  @MainActor @_lifetime(scope: copy scope)
  public func beginSheetModal<D: NSDocument>(for window: NSWindow, using scope: inout DocumentScope<D>) async -> Response {
    let doc = scope.owner
    guard doc.owns(window) else { return .cancel }
    if alertStyle == .critical, let sheet = (doc as? Document)?.presentation, !sheet.interrupted,
       sheet.window === window, let attached = window.attachedSheet, attached === sheet.attached {
      sheet.interrupted = true
      return await withCheckedContinuation { result in
        super.beginSheetModal(for: window) { response in
          sheet.interrupted = false
          sheet.deferred?()
          result.resume(returning: response)
        }
      }
    }
    return await scope.performActivity { activity, finish in
      self.beginSheetModal(for: window, using: activity, completionHandler: finish)
    }
  }

  public func beginSheetModal<D: NSDocument>(
    for window: NSWindow, using activity: consuming Activity<D>,
    completionHandler: @escaping @once @MainActor (consuming Activity<D>, Response) -> Void
  ) {
    let doc = activity.document
    guard doc.owns(window) else {
      return completionHandler(activity, .cancel)
    }
    let completion = withoutActuallyDeiniting(completionHandler) { Callback($0) }
    let sheet = Sheet(window)
    if alertStyle != .critical {
      sheet.attached = self.window
      (doc as? Document)?.presentation = sheet
    }
    super.beginSheetModal(for: window) { response in
      (doc as? Document)?.presentation = nil
      sheet.dismiss { completion.take()(Activity(doc), response) }
    }
  }
  @available(*, unavailable, message: "Use an activity")
  public override func beginSheetModal(
    for window: NSWindow, completionHandler handler: ((Response) -> Void)? = nil
  ) {
    super.beginSheetModal(for: window, completionHandler: handler)
  }
  @available(*, unavailable, message: "Use an activity")
  @nonobjc public override func beginSheetModal(for window: NSWindow) async -> Response {
    await super.beginSheetModal(for: window)
  }
}
