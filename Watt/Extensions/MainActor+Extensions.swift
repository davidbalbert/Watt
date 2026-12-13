//
//  MainActor+Extensions.swift
//  Watt
//
//  Created by David Albert on 2/15/24.
//

import Foundation

extension MainActor {
    @unsafe
    @_unavailableFromAsync
    static func unsafeIgnoreActorIsolation<T: Sendable>(_ operation: @MainActor () throws -> T) rethrows -> T {
        try withoutActuallyEscaping(operation) { fn in
            let rawFn = unsafe unsafeBitCast(fn, to: (() throws -> T).self)
            return try rawFn()
        }
    }
}
