# DocumentKit

Use a `DocumentScope` to request a document activity or file access. A scope is permission to **queue** work. It doesn't mean the document is idle or that you hold either grant.

## When to create a scope

Use `document.withScope` at an independent event, such as a user action or a filesystem notification. Two independent events for the same document can each have a scope.

```swift
let url = document.withScope { scope in
    scope.performSynchronousFileAccess { fileAccess in fileAccess.fileURL }
}
```

The async overload keeps the scope across `await`. Neither overload checks whether the event is independent. A nested run loop can deliver an unrelated event, and a callback on another queue can still be part of the same operation.

Ask: **If AppKit queues this request behind the current operation, can the current operation finish without it?** If not, don't create a scope. Starting a `Task`, changing queues, or entering a callback doesn't break that dependency. For example, if a coordinated read waits for a revert, the revert must use the read's permission. A new activity for that revert could wait forever behind the read.

* Pass an existing scope `inout` to helpers that request work. Prefer extending the scope when the helper needs its document, so callers can't pass a different one.
* Inside an activity, use the activity for sheets and file access. Use `continueActivity` around synchronous AppKit calls that themselves request an activity, not to skip the queue for an unrelated event.
* Inside file access, use `fileAccess.document`. Don't request another access or activity. Nested access returns the activity and result to its completion handler after releasing file access. Pass the activity's `finish` as that handler to end both.

## Overriding save methods

On the standard save path, AppKit holds file access when it calls `writeSafely(to:ofType:for:)`, both URL-based `write` methods, and `updateChangeCount(withToken:for:)`. Override the corresponding method with a trailing `using fileAccess: borrowing FileAccess<DocumentKit.Document>` parameter. Check `fileAccess.document === self` before using the receiver. Don't acquire or finish access, or call the raw hooks directly. The defaults forward to AppKit; in particular, call `super` from `writeSafely` to preserve AppKit's safe replacement behavior.

The ordinary `updateChangeCount(_:)` can also run outside file access. Likewise, the default implementation of `canClose` requests an activity, so an override can run before that request. Neither method receives a permission.

## How work finishes

Synchronous file access ends when the closure returns. For asynchronous work, call `finish(activity, result)` or `finish(fileAccess, result)` once, or transfer that completion to another `@once` handler. `finish` consumes the permission so you can't use it afterward. For a non-async activity, use `finish(activity)`.

Save can block the main thread waiting for a grant. `fileAccess.makeMainThreadCallback` uses `continueAsynchronousWorkOnMainThread` to resume work even during that wait. The callback schedules the work and returns immediately. If an accessor must stay open until the work completes, the caller must keep it open. The async scope methods release AppKit inline and return the result on a later main-queue turn. Request a follow-up activity after that `await`.

Swift checks ownership and lifetimes with `OnceFunctions` and `Lifetimes`. An `@once` function can't be a stored property, so the obligation travels separately from the permission. At copyable block boundaries, `withoutActuallyDeiniting` traps if the wrapper is destroyed unused, and `Callback.take()` rejects repeats. A callback retained forever can still stall the document. Swift can't prove event independence, document or window identity, or the behavior of arbitrary AppKit calls. Review new `withScope` calls accordingly.

## Building this experiment

Xcode 27.3 (27C47) doesn't recognize `@once`. Install the [December 11 Swift development snapshot](https://download.swift.org/development/xcode/swift-DEVELOPMENT-SNAPSHOT-2026-12-11-a/swift-DEVELOPMENT-SNAPSHOT-2026-12-11-a-osx.pkg). From the repository root with submodules initialized, use Xcode's package resolver and the snapshot compiler. Whole-module compilation avoids a snapshot assertion emitting `ScrollManager`'s isolated deinitializer.

```sh
export DEVELOPER_DIR=/Applications/Xcode_27.3.app
xcodebuild build-for-testing -scheme UnitTests -destination platform=macOS \
  -derivedDataPath "$PWD/.build" CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO \
  SWIFT_EXEC=/Library/Developer/Toolchains/swift-DEVELOPMENT-SNAPSHOT-2026-12-11-a.xctoolchain/usr/bin/swiftc \
  SWIFT_COMPILATION_MODE=wholemodule 'OTHER_SWIFT_FLAGS=$(inherited) -no-emit-module-separately-wmo'
xcodebuild test-without-building -xctestrun .build/Build/Products/*.xctestrun -destination platform=macOS
```
