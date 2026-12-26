// ===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2017-2024 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
// ===----------------------------------------------------------------------===//

// Changed by rule.codes: the selector over epoll and kqueue stands on `Kernel.Event.Source`, in the
// place of the backends of `SelectorEpoll.swift` and `SelectorKqueue.swift`. Every registration is
// lent, since NIO's channels own their descriptors, and level triggered, since a channel reads a
// bounded amount per turn.

#if canImport(Darwin) || (os(Linux) && !SWIFTNIO_USE_IO_URING)

    import NIOConcurrencyHelpers
    import NIOCore

    @_spi(Syscall) import Kernel_Event
    @_spi(Syscall) import POSIX_Kernel_Descriptor

    extension SelectorEventSet {
        fileprivate var sourceInterest: Kernel.Event.Interest {
            var interest: Kernel.Event.Interest = []
            if self.contains(.read) {
                interest.insert(.readable)
            }
            if self.contains(.write) {
                interest.insert(.write)
            }
            if self.contains(.readEOF) {
                interest.insert(.hangup)
            }
            return interest
        }

        fileprivate init(sourceEvent event: Kernel.Event) {
            var set: SelectorEventSet = ._none
            if event.interest.contains(.read) {
                set.formUnion(.read)
            }
            if event.interest.contains(.write) {
                set.formUnion(.write)
            }
            if event.flags.contains(.hangup(.read)) {
                set.formUnion(.readEOF)
            }
            #if canImport(Darwin)
                if event.flags.contains(.error) {
                    set.formUnion(.reset)
                }
            #else
                if event.flags.contains(.error) {
                    set.formUnion(.error)
                }
                if event.flags.contains(.hangup) {
                    set.formUnion(.reset)
                }
            #endif
            self = set
        }
    }

    extension IOError {
        fileprivate init(_ error: Kernel.Event.Driver.Error, reason: String) {
            let code: CInt =
                switch error {
                case .platform(let code): code.posix ?? EINVAL
                case .invalidDescriptor: EBADF
                case .notRegistered: ENOENT
                case .unsupportedPlatform: ENOSYS
                }
            self.init(errnoCode: code, reason: reason)
        }
    }

    private func withLentDescriptor<T>(
        _ fileDescriptor: CInt,
        reason: String,
        _ body: (borrowing Kernel.Descriptor) throws(Kernel.Event.Driver.Error) -> T
    ) throws -> T {
        let descriptor = Kernel.Descriptor(_rawValue: fileDescriptor)
        let result: Result<T, Kernel.Event.Driver.Error>
        do throws(Kernel.Event.Driver.Error) {
            result = .success(try body(descriptor))
        } catch {
            result = .failure(error)
        }
        _ = descriptor.take()
        switch result {
        case .success(let value):
            return value

        case .failure(let error):
            throw IOError(error, reason: reason)
        }
    }

    extension Selector: _SelectorBackendProtocol {
        func initialiseState0() throws {
            do throws(Kernel.Event.Driver.Error) {
                let source = try Kernel.Event.Source.platform()
                #if os(Linux)
                    self.timer = try source.timer()
                #endif
                self.selectorFD = source.rawDescriptor
                self.wakeupChannel = source.wakeup
                self.source = consume source
            } catch {
                throw IOError(error, reason: "Kernel.Event.Source")
            }
            self.lifecycleState = .open
        }

        func deinitAssertions0() {
            assert(self.wakeupChannel == nil || self.lifecycleState == .closed, "source left open, forgot close?")
        }

        func register0(
            selectableFD: CInt,
            fileDescriptor: CInt,
            interested: SelectorEventSet,
            registrationID: SelectorRegistrationID
        ) throws {
            let id = try withLentDescriptor(fileDescriptor, reason: "register") {
                descriptor throws(Kernel.Event.Driver.Error) in
                try self.source!.register(lent: descriptor, interest: interested.sourceInterest, trigger: .level)
            }
            self.sourceIDs[fileDescriptor] = id
            self.sourceDescriptors[id] = fileDescriptor
        }

        func reregister0(
            selectableFD: CInt,
            fileDescriptor: CInt,
            oldInterested: SelectorEventSet,
            newInterested: SelectorEventSet,
            registrationID: SelectorRegistrationID
        ) throws {
            guard let id = self.sourceIDs[fileDescriptor] else {
                throw IOError(errnoCode: ENOENT, reason: "reregister")
            }
            try withLentDescriptor(fileDescriptor, reason: "reregister") {
                descriptor throws(Kernel.Event.Driver.Error) in
                try self.source!.modify(id: id, interest: newInterested.sourceInterest, lent: descriptor)
            }
        }

        func deregister0(
            selectableFD: CInt,
            fileDescriptor: CInt,
            oldInterested: SelectorEventSet,
            registrationID: SelectorRegistrationID
        ) throws {
            guard let id = self.sourceIDs.removeValue(forKey: fileDescriptor) else {
                throw IOError(errnoCode: ENOENT, reason: "deregister")
            }
            self.sourceDescriptors[id] = nil
            try withLentDescriptor(fileDescriptor, reason: "deregister") {
                descriptor throws(Kernel.Event.Driver.Error) in
                try self.source!.deregister(id: id, lent: descriptor)
            }
        }

        @usableFromInline
        func whenReady0(
            strategy: SelectorStrategy,
            onLoopBegin loopStart: () -> Void,
            _ body: (SelectorEvent<R>) throws -> Void
        ) throws {
            assert(self.myThread.isCurrentSlow)
            guard self.lifecycleState == .open else {
                throw IOError(errnoCode: EBADF, reason: "can't call whenReady for selector as it's \(self.lifecycleState).")
            }

            let ready: Int
            do throws(Kernel.Event.Driver.Error) {
                var deadline: Clock.Continuous.Deadline? = nil
                switch strategy {
                case .now:
                    deadline = .at(Clock.Continuous.now)

                case .block:
                    ()

                case .blockUntilTimeout(let timeAmount):
                    #if os(Linux)
                        let next = NIODeadline.now() + timeAmount
                        if next < self.earliestTimer,
                            case .at(let instant) = Clock.Continuous.Deadline.after(
                                .nanoseconds(timeAmount.nanoseconds),
                                from: Clock.Continuous.now
                            )
                        {
                            self.earliestTimer = next
                            try self.source!.arm(id: self.timer, at: instant)
                        }
                    #else
                        let longest: Int64 = 100_000_000 * 1_000_000_000
                        deadline = .after(
                            .nanoseconds(min(timeAmount.nanoseconds, longest)),
                            from: Clock.Continuous.now
                        )
                    #endif
                }
                ready = Int(clamping: try self.source!.poll(deadline: deadline, into: &self.readyEvents))
            } catch {
                throw IOError(error, reason: "Kernel.Event.Source.poll")
            }

            loopStart()

            for index in 0..<ready {
                let event = self.readyEvents[index]
                #if os(Linux)
                    if event.id == self.timer {
                        self.earliestTimer = .distantFuture
                        continue
                    }
                #endif
                guard let fileDescriptor = self.sourceDescriptors[event.id],
                    let registration = self.registrations[Int(fileDescriptor)]
                else {
                    continue
                }

                var selectorEvent = SelectorEventSet(sourceEvent: event)
                #if canImport(Darwin)
                    if !registration.interested.contains(.readEOF) {
                        selectorEvent.subtract(.readEOF)
                    }
                #endif
                assert(
                    index != 0 || selectorEvent.isSubset(of: registration.interested),
                    "selectorEvent: \(selectorEvent), registration: \(registration)"
                )

                selectorEvent = selectorEvent.intersection(registration.interested)

                guard selectorEvent != ._none else {
                    continue
                }
                try body(SelectorEvent(io: selectorEvent, registration: registration))
            }
        }

        func close0() throws {
            self.externalSelectorFDLock.withLock {
                self.source.take()?.close()
                self.wakeupChannel = nil
                self.selectorFD = -1
            }
            self.sourceIDs.removeAll()
            self.sourceDescriptors.removeAll()
        }

        func wakeup0() throws {
            assert(!self.myThread.isCurrentSlow)
            try self.externalSelectorFDLock.withLock {
                guard let wakeupChannel = self.wakeupChannel else {
                    #if os(Linux)
                        throw EventLoopError.shutdown
                    #else
                        throw EventLoopError._shutdown
                    #endif
                }
                wakeupChannel.wake()
            }
        }
    }

#endif
