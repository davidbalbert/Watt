//
//  MainActor+Extensions.swift
//  Watt
//
//  Created by David Albert on 2/15/24.
//

import Foundation

extension MainActor {
    // Runs operation on the current thread as if it were on the main actor, without checking.
    // Only use it when something other than Swift guarantees that nothing else is using main
    // actor state, e.g. NSDocument blocking the main thread while it reads or writes on a
    // background thread.
    //
    // Like assumeIsolated, the result must be Sendable, so anything leaving the main actor is checked.
    @unsafe
    @_unavailableFromAsync
    static func unsafeIgnoreActorIsolation<T: Sendable>(_ operation: @MainActor () throws -> T) rethrows -> T {
        try withoutActuallyEscaping(operation) { fn in
            let rawFn = unsafe unsafeBitCast(fn, to: (() throws -> T).self)
            return try rawFn()
        }
    }
}
