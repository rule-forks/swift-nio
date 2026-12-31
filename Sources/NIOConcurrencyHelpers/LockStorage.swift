//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2017-2022 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

// Changed by rule.codes: the lock is rule.codes' `Kernel.Thread`.

internal import Kernel_Thread

@usableFromInline
final class LockStorage<Value> {

    @usableFromInline
    var value: Value

    #if os(Windows)
        let mutex: Kernel.Thread.Mutex
    #elseif DEBUG
        let mutex: Kernel.Thread.Mutex.Inline.Checked
    #else
        let mutex: Kernel.Thread.Mutex.Inline
    #endif

    @usableFromInline
    init(value: Value) {
        self.value = value
        #if os(Windows)
            self.mutex = Kernel.Thread.Mutex()
        #elseif DEBUG
            self.mutex = Kernel.Thread.Mutex.Inline.Checked()
        #else
            self.mutex = Kernel.Thread.Mutex.Inline()
        #endif
    }
}

extension LockStorage {

    @inlinable
    static func create(value: Value) -> LockStorage<Value> {
        LockStorage(value: value)
    }

    @usableFromInline
    func lock() {
        #if DEBUG && !os(Windows)
            do throws(Kernel.Thread.Mutex.Lock.Error) {
                try self.mutex.lock()
            } catch {
                preconditionFailure("\(#function) failed in pthread_mutex: \(error)")
            }
        #else
            self.mutex.lock()
        #endif
    }

    @usableFromInline
    func unlock() {
        #if DEBUG && !os(Windows)
            do throws(Kernel.Thread.Mutex.Lock.Error) {
                try self.mutex.unlock()
            } catch {
                preconditionFailure("\(#function) failed in pthread_mutex: \(error)")
            }
        #else
            self.mutex.unlock()
        #endif
    }

    @inlinable
    func withLockedValue<T>(_ mutate: (inout Value) throws -> T) rethrows -> T {
        self.lock()
        defer { self.unlock() }
        return try mutate(&self.value)
    }
}
