# DocumentKit

Use a `DocumentScope` to request a document activity or file access. A scope is permission to **queue** work. It doesn't mean the document is idle or that you hold either grant.

## When to create a scope

Only event entry points import `@_spi(EntryPoints) import DocumentKit`. Create a scope for an independent request, such as a user action or a filesystem notification. Two independent events for the same document can each have a scope.

Ask: **If AppKit queues this request behind the current operation, can the current operation finish without it?** If not, don't create a scope. Starting a `Task`, changing queues, or entering a callback doesn't break that dependency. For example, if a coordinated read waits for a revert, the revert must use the read's permission. A new activity for that revert could wait forever behind the read.

* Pass an existing scope `inout` to helpers that request work. Prefer extending the scope when the helper needs its document, so callers can't pass a different one.
* Inside an activity, use the activity for sheets and file access. Use `continueActivity` around synchronous AppKit calls that themselves request an activity, not to skip the queue for an unrelated event.
* Inside file access, use `fileAccess.document`. Don't request another access or activity. For nested access, `fileAccess.finish()` releases access and returns the parent activity. `finish(returning:)` ends the whole operation.
* In an AppKit override, check what the calling path already holds. The standard save path already holds file access; don't acquire or finish it. `WriteAccess` is an alias for borrowed file access, not proof that AppKit initiated a save. If you override `write(to:ofType:using:)`, check `fileAccess.document === self` before using the receiver. Don't invoke the raw writing hook directly.

## How work finishes

Synchronous file access ends when the closure returns. Finish an owned permission exactly once or transfer it, for example to a sheet or a one-shot `makeCallback` handler. Destruction checks for abandoned work; it doesn't finish it. A callback retained forever can still stall the document.

Save can block the main thread waiting for a grant. Use `work.continueAsynchronousWorkOnMainThread` for work that must run there to release it. A main-actor task alone can't guarantee progress. The async scope methods release AppKit inline and return the result on a later main-queue turn. Request a follow-up activity after that `await`.

Swift checks ownership and lifetimes with the experimental `Lifetimes` feature. It can't prove that an entry point is independent, that two instances of the same type are identical, or that arbitrary AppKit calls follow these rules. Review new SPI imports and scope initializers accordingly.
