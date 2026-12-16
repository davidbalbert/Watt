import AppKit
public import SyncBridge
import Synchronization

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

extension DocumentScope {
  @MainActor @_lifetime(self: copy self) public mutating func performActivity<R>(
    withSynchronousWaiting wait: Bool = false,
    _ start: @escaping @MainActor (consuming Activity<D, Root<R>>) -> Void
  ) async -> R {
    let doc = owner
    return await withCheckedContinuation { result in
      doc.begin(wait: wait) { done in
        start(
          Activity(
            doc,
            Root { value in
              // Release inline even in AppKit's synchronous Save wait. Let Save unwind
              // before the caller can request another activity (e.g. an error sheet).
              done()
              DispatchQueue.main.async { result.resume(returning: value) }
            }))
      }
    }
  }
  @MainActor @_lifetime(self: copy self) public mutating func performAsynchronousFileAccess<R>(
    _ start: @escaping @MainActor (consuming FileAccess<D, Root<R>>) -> Void
  ) async -> R {
    let doc = owner
    return await withCheckedContinuation { result in
      doc.access { done in
        start(
          FileAccess(
            doc,
            Root { value in
              done()
              DispatchQueue.main.async { result.resume(returning: value) }
            }))
      }
    }
  }
}

extension DocumentScope {
  @_lifetime(self: copy self) public mutating func performSynchronousFileAccess<Value>(
    _ body: (borrowing BorrowedFileAccess<D>) -> Value
  ) -> Value {
    synchronousAccess(owner, body)
  }

  @MainActor @_lifetime(self: copy self) public mutating func performActivity(
    withSynchronousWaiting wait: Bool,
    using start: @escaping @MainActor (consuming Activity<D, Root<Void>>) -> Void
  ) {
    let doc = owner
    doc.begin(wait: wait) { done in start(Activity(doc, Root { _ in done() })) }
  }
}

// MARK: - Completion ownership
public enum Borrowed: Sendable {}
public protocol Completion: Sendable {
  associatedtype Result: Sendable
  @MainActor func complete(_ value: Result)
}
public struct Root<Result: Sendable>: Completion {
  fileprivate let end: @MainActor (Result) -> Void
  @MainActor public func complete(_ value: Result) { end(value) }
}
public struct Nested<Parent: Completion>: Completion {
  fileprivate let done: @MainActor () -> Void
  fileprivate let parent: Parent
  @MainActor public func complete(_ value: Parent.Result) {
    done()
    parent.complete(value)
  }
}
// Swift cannot make Foundation's callback single-use. Check at exactly that boundary.
private final class Once<R: Sendable>: Sendable {
  private let state: Mutex<R?>
  init(_ finish: R) { state = Mutex(finish) }
  func take() -> R {
    state.withLock { slot in
      precondition(slot != nil, "Repeated callback")
      defer { slot = nil }
      return slot!
    }
  }
  deinit { precondition(state.withLock { $0 == nil }, "Dropped callback") }
}
public typealias BorrowedFileAccess<D: NSDocument> = FileAccess<D, Borrowed>

// A permission carries one obligation. A borrowed file grant has none.
private struct Obligation<Exit: Sendable>: ~Copyable {
  private var value: Exit?
  init(_ value: Exit?) { self.value = value }
  consuming func take() -> Exit {
    let result = value!
    value = nil
    return result
  }
  deinit { precondition(value == nil, "Unfinished document operation") }
}

// MARK: - Permissions
public struct Activity<D: NSDocument, Exit: Completion>: ~Copyable, ~Escapable {
  public let document: D
  fileprivate var obligation: Obligation<Exit>
  @_lifetime(borrow document) fileprivate init(_ document: borrowing D, _ exit: Exit) {
    self.document = copy document
    obligation = Obligation(exit)
  }
  @MainActor @_lifetime(copy fileAccess) fileprivate init(
    ending fileAccess: consuming FileAccess<D, Nested<Exit>>
  ) {
    document = fileAccess.document
    let nested = fileAccess.obligation.take()
    nested.done()
    obligation = Obligation(nested.parent)
  }
}

public struct FileAccess<D: NSDocument, Exit: Sendable>: ~Copyable, ~Escapable {
  public let document: D
  fileprivate var obligation: Obligation<Exit>
  @_lifetime(borrow document) fileprivate init(_ document: borrowing D, _ exit: Exit?) {
    self.document = copy document
    obligation = Obligation(exit)
  }
  public var fileURL: URL? { document.fileURL }
  public var fileType: String? { document.fileType }
  public var fileModificationDate: Date? { document.fileModificationDate }
}

// MARK: - Escaping callbacks
public struct Resumption<Token: ~Copyable & ~Escapable>: ~Copyable, ~Escapable {
  fileprivate typealias Body = @MainActor (consuming Token) -> Void
  private var schedule: (@Sendable (@escaping Body) -> Void)?
  @_lifetime(borrow document) fileprivate init(
    _ document: borrowing NSDocument, _ schedule: @escaping @Sendable (@escaping Body) -> Void
  ) {
    self.schedule = schedule
  }
  public consuming func continueAsynchronousWorkOnMainThread(
    _ body: @escaping @MainActor (consuming Token) -> Void
  ) {
    let run = schedule!
    schedule = nil
    run(body)
  }
  deinit { precondition(schedule == nil, "Unused resumption") }
}

private func callback<D: NSDocument, E: Completion, Input, T: ~Copyable & ~Escapable>(
  _ doc: D, _ exit: E, _ body: @escaping @Sendable (Input, consuming Resumption<T>) -> Void,
  restore: @escaping @MainActor (D, E, @MainActor (consuming T) -> Void) -> Void
) -> @Sendable (Input) -> Void {
  let once = Once { @Sendable (input: Input) in
    body(
      input,
      Resumption(doc) { next in
        doc.continueAsynchronousWorkOnMainThread {
          MainActor.assumeIsolated { restore(doc, exit, next) }
        }
      })
  }
  return { input in once.take()(input) }
}

// MARK: - Finishing and transferring work
extension FileAccess where Exit: Completion {
  @MainActor public consuming func finish(returning value: Exit.Result) {
    obligation.take().complete(value)
  }
  @MainActor @_lifetime(copy self) public consuming func finish<P>() -> Activity<D, P>
  where Exit == Nested<P> {
    Activity<D, P>(ending: self)
  }
  public consuming func makeCallback<Input>(
    _ body: @escaping @Sendable (Input, consuming Resumption<Self>) -> Void
  ) -> @Sendable (Input) -> Void {
    callback(document, obligation.take(), body) { doc, end, next in next(Self(doc, end)) }
  }
}
extension Activity {
  @MainActor public consuming func finish(returning value: Exit.Result) {
    obligation.take().complete(value)
  }
  public consuming func makeCallback<Input>(
    _ body: @escaping @Sendable (Input, consuming Resumption<Self>) -> Void
  ) -> @Sendable (Input) -> Void {
    callback(document, obligation.take(), body) { doc, end, next in next(Self(doc, end)) }
  }
}
extension Activity where Exit == Root<Void> {
  @MainActor public consuming func finish() { finish(returning: ()) }
}
extension FileAccess where Exit == Root<Void> {
  @MainActor public consuming func finish() { finish(returning: ()) }
}

// MARK: - File access
extension Activity {
  @MainActor public consuming func performAsynchronousFileAccess(
    _ start: @escaping @MainActor (consuming FileAccess<D, Nested<Exit>>) -> Void
  ) {
    let doc = document
    let parent = obligation.take()
    doc.access { done in start(FileAccess(doc, Nested(done: done, parent: parent))) }
  }
}
extension Activity {
  @MainActor @_lifetime(self: copy self) public mutating func performSynchronousFileAccess<Value>(
    _ body: @MainActor (borrowing BorrowedFileAccess<D>) -> Value
  ) -> Value {
    synchronousAccess(document, body)
  }
}

private func synchronousAccess<D: NSDocument, Value>(
  _ doc: D, _ body: (borrowing BorrowedFileAccess<D>) -> Value
) -> Value {
  var result: Value?
  // The Objective-C bridge clears its capture before this dynamic extent ends.
  withoutActuallyEscaping(body) { invoke in
    PerformSynchronousFileAccess(doc) { result = invoke(BorrowedFileAccess(doc, nil)) }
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
  func begin(
    wait: Bool = false, _ body: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void
  ) {
    performActivity(withSynchronousWaiting: wait) { done in body { done() } }
  }
  func access(
    _ body: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void
  ) {
    performAsynchronousFileAccess { done in body { done() } }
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

  public typealias WriteAccess = BorrowedFileAccess<Document>

  // AppKit already holds file access on the standard save path. Don't reacquire it.
  @available(*, unavailable, message: "Override write(to:ofType:using:) instead")
  public nonisolated final override func write(to url: URL, ofType type: String) throws {
    try write(to: url, ofType: type, using: WriteAccess(self, nil))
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
    completionHandler: @escaping @MainActor (Bool, consuming Self) -> Void
  ) {
    let doc = document
    precondition(doc.owns(window), "The window must belong to the activity's document")
    let end = obligation.take()
    let sheet = Sheet(window)
    let presentation = ErrorPresentation { recovered in
      (doc as? Document)?.presentation = nil
      sheet.dismiss { completionHandler(recovered, Self(doc, end)) }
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
    return await scope.performActivity { activity in
      self.beginSheetModal(for: window, using: activity)
    }
  }

  public func beginSheetModal<D: NSDocument, P: Completion>(
    for window: NSWindow, using activity: consuming Activity<D, P>
  ) where P.Result == Response {
    beginSheetModal(for: window, using: activity) { response, activity in
      activity.finish(returning: response)
    }
  }
  public func beginSheetModal<D: NSDocument, P: Completion>(
    for window: NSWindow, using activity: consuming Activity<D, P>,
    completionHandler: @escaping @MainActor (Response, consuming Activity<D, P>) -> Void
  ) {
    let doc = activity.document
    guard doc.owns(window) else {
      return completionHandler(.cancel, activity)
    }
    let end = activity.obligation.take()
    let sheet = Sheet(window)
    if alertStyle != .critical {
      sheet.attached = self.window
      (doc as? Document)?.presentation = sheet
    }
    super.beginSheetModal(for: window) { response in
      (doc as? Document)?.presentation = nil
      sheet.dismiss { completionHandler(response, Activity(doc, end)) }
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
