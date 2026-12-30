import AppKit
public import SyncBridge

// MARK: - Independent requests
/// One independent event can request activities or file access. Pass its
/// request to helpers rather than starting work that could wait on itself.
public struct DocumentRequest<D: NSDocument>: ~Copyable, ~Escapable {
  let document: D
  @_lifetime(borrow document)
  fileprivate init(_ document: borrowing D) {
    self.document = copy document
  }
}

// A protocol extension preserves the concrete document type in the closure.
extension NSObjectProtocol where Self: NSDocument {
  /// Start an independent request. Don't start another for work this request waits for.
  public func withRequest<R>(_ body: (inout DocumentRequest<Self>) throws -> R) rethrows -> R {
    var request = DocumentRequest(self)
    return try body(&request)
  }

  /// Keep one independent request across suspension.
  @MainActor public func withRequest<R>(
    _ body: @MainActor (inout DocumentRequest<Self>) async throws -> R
  ) async rethrows -> R {
    var request = DocumentRequest(self)
    return try await body(&request)
  }
}

// AppKit accepts copyable blocks. withoutActuallyDeiniting checks for drops;
// take checks for repeats. Only the main actor can take the value.
@MainActor private final class Once<Value: ~Copyable> {
  private var value: Value?
  init(_ value: consuming Value) { self.value = consume value }
  func take() -> Value {
    guard let value = value.take() else { preconditionFailure("Value already taken") }
    return value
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

extension DocumentRequest {
  @MainActor @_lifetime(self: copy self) public mutating func performActivity(
    withSynchronousWaiting wait: Bool,
    using start: @escaping @once @MainActor (
      consuming Activity<D>, @escaping @once @MainActor (consuming Activity<D>) -> Void
    ) -> Void
  ) {
    let callback = withoutActuallyDeiniting(start, do: Once.init)
    document.performActivity(withSynchronousWaiting: wait) { [document] done in
      callback.take()(Activity(document)) { activity in
        precondition(activity.document === document)
        done()
      }
    }
  }

  @MainActor @_lifetime(self: copy self) public mutating func performActivity<R: Sendable>(
    _ start: @escaping @once @MainActor (
      consuming Activity<D>, @escaping @once @MainActor (consuming Activity<D>, R) -> Void
    ) -> Void
  ) async -> R {
    let callback = withoutActuallyDeiniting(start, do: Once.init)
    return await withCheckedContinuation { [document] result in
      document.performActivity(withSynchronousWaiting: false) { done in
        callback.take()(Activity(document)) { activity, value in
          precondition(activity.document === document)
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
    let callback = withoutActuallyDeiniting(start, do: Once.init)
    return await withCheckedContinuation { [document] result in
      document.performAsynchronousFileAccess { done in
        callback.take()(FileAccess(document)) { fileAccess, value in
          precondition(fileAccess.document === document)
          done()
          DispatchQueue.main.async { result.resume(returning: value) }
        }
      }
    }
  }

  @_lifetime(self: copy self) public mutating func performSynchronousFileAccess<Value>(
    _ body: (borrowing FileAccess<D>) -> Value
  ) -> Value {
    synchronousAccess(document, body)
  }
}

extension Activity {
  @MainActor public consuming func performAsynchronousFileAccess<R>(
    completionHandler: @escaping @once @MainActor (consuming Activity<D>, R) -> Void,
    using start: @escaping @once @MainActor (
      consuming FileAccess<D>, @escaping @once @MainActor (consuming FileAccess<D>, R) -> Void
    ) -> Void
  ) {
    let begin: @once @MainActor (@escaping () -> Void) -> Void = { [document] done in
      start(FileAccess(document)) { fileAccess, value in
        precondition(fileAccess.document === document)
        done()
        completionHandler(Activity(document), value)
      }
    }
    let callback = withoutActuallyDeiniting(begin, do: Once.init)
    document.performAsynchronousFileAccess { done in callback.take()(done) }
  }

  @MainActor @_lifetime(self: copy self) public mutating func performSynchronousFileAccess<Value>(
    _ body: @MainActor (borrowing FileAccess<D>) -> Value
  ) -> Value {
    synchronousAccess(document, body)
  }
}

extension FileAccess {
  /// Transfer access to a one-shot callback. Invoking it schedules the body
  /// through AppKit, even while Save waits synchronously on the main thread.
  @MainActor public consuming func makeMainThreadCallback<Input: Sendable>(
    _ body: @escaping @once @MainActor (consuming Self, Input) -> Void
  ) -> @Sendable (Input) -> Void {
    let callback = withoutActuallyDeiniting(body, do: Once.init)
    return { [document] input in
      document.continueAsynchronousWorkOnMainThread {
        MainActor.assumeIsolated { callback.take()(Self(document), input) }
      }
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

  @available(*, unavailable, message: "Use DocumentRequest.performActivity")
  public final override func performActivity(
    withSynchronousWaiting wait: Bool, using body: @escaping (@escaping () -> Void) -> Void
  ) {
    super.performActivity(withSynchronousWaiting: wait, using: body)
  }
  @available(*, unavailable, message: "Use an activity")
  public final override func continueActivity(_ body: () -> Void) { super.continueActivity(body) }
  @available(*, unavailable, message: "Use DocumentRequest or an activity")
  public nonisolated final override func performAsynchronousFileAccess(
    _ body: @escaping (@escaping () -> Void) -> Void
  ) {
    super.performAsynchronousFileAccess(body)
  }

  // AppKit already holds file access on the standard save path. Don't reacquire it.
  @available(*, unavailable, message: "Override writeSafely(to:ofType:for:using:) instead")
  public nonisolated final override func writeSafely(
    to url: URL, ofType type: String, for operation: SaveOperationType
  ) throws {
    try writeSafely(to: url, ofType: type, for: operation, using: FileAccess(self))
  }
  open nonisolated func writeSafely(
    to url: URL, ofType type: String, for operation: SaveOperationType,
    using fileAccess: borrowing FileAccess<Document>
  ) throws {
    precondition(self === fileAccess.document)
    try super.writeSafely(to: url, ofType: type, for: operation)
  }

  @available(*, unavailable, message: "Override write(to:ofType:for:originalContentsURL:using:) instead")
  public nonisolated final override func write(
    to url: URL, ofType type: String, for operation: SaveOperationType, originalContentsURL original: URL?
  ) throws {
    try write(to: url, ofType: type, for: operation, originalContentsURL: original, using: FileAccess(self))
  }
  open nonisolated func write(
    to url: URL, ofType type: String, for operation: SaveOperationType, originalContentsURL original: URL?,
    using fileAccess: borrowing FileAccess<Document>
  ) throws {
    precondition(self === fileAccess.document)
    try super.write(to: url, ofType: type, for: operation, originalContentsURL: original)
  }

  @available(*, unavailable, message: "Override write(to:ofType:using:) instead")
  public nonisolated final override func write(to url: URL, ofType type: String) throws {
    try write(to: url, ofType: type, using: FileAccess(self))
  }
  open nonisolated func write(
    to url: URL, ofType type: String,
    using fileAccess: borrowing FileAccess<Document>
  ) throws {
    precondition(self === fileAccess.document)
    return try super.write(to: url, ofType: type)
  }

  // Only the token-based overload consistently runs under file access.
  @available(*, unavailable, message: "Override updateChangeCount(withToken:for:using:) instead")
  public final override func updateChangeCount(withToken token: Any, for operation: SaveOperationType) {
    updateChangeCount(withToken: token, for: operation, using: FileAccess(self))
  }
  open func updateChangeCount(
    withToken token: Any, for operation: SaveOperationType, using fileAccess: borrowing FileAccess<Document>
  ) {
    precondition(self === fileAccess.document)
    super.updateChangeCount(withToken: token, for: operation)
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
    precondition(document.owns(window), "The window must belong to the activity's document")
    let completion = withoutActuallyDeiniting(completionHandler, do: Once.init)
    let sheet = Sheet(window)
    let presentation = ErrorPresentation { [document] recovered in
      (document as? Document)?.presentation = nil
      sheet.dismiss { completion.take()(Self(document), recovered) }
    }
    let previous = window.attachedSheet
    document.presentError(
      error, modalFor: window, delegate: ErrorPresentation.self,
      didPresent: #selector(ErrorPresentation.presented(_:contextInfo:)),
      contextInfo: Unmanaged.passRetained(presentation).toOpaque())
    if previous == nil, let attached = window.attachedSheet {
      sheet.attached = attached
      (document as? Document)?.presentation = sheet
    }
  }
}

public final class Alert: NSAlert {
  public typealias Response = NSApplication.ModalResponse
  @MainActor @_lifetime(request: copy request)
  public func beginSheetModal<D: NSDocument>(for window: NSWindow, using request: inout DocumentRequest<D>) async -> Response {
    let doc = request.document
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
    return await request.performActivity { activity, finish in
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
    let completion = withoutActuallyDeiniting(completionHandler, do: Once.init)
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
