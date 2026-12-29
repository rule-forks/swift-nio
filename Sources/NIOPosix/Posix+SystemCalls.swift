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

// Changed by rule.codes: on Linux and Apple's platforms these system calls of `Posix` are made by `Kernel` of
// rule-codes/kernel. `System.swift` keeps Apple's for the other systems.

#if canImport(Darwin) || os(Linux)

    import Kernel
    import NIOCore

    @_spi(Syscall) import POSIX_Kernel_Descriptor

    #if os(Linux)
        import CNIOLinux
    #else
        import CNIODarwin
    #endif

    extension Kernel.Socket.Address.Family {
        fileprivate init(_ family: NIOBSDSocket.ProtocolFamily) {
            self.init(rawValue: family.rawValue)
        }
    }

    extension Kernel.Socket.Kind {
        fileprivate init(_ type: NIOBSDSocket.SocketType) {
            self.init(rawValue: type.rawValue)
        }
    }

    extension CInt {
        fileprivate init(_ subtype: NIOBSDSocket.ProtocolSubtype) {
            self = subtype.rawValue
        }
    }

    extension Posix {
        @inline(__always)
        private static func lend<T: ~Copyable, Failure: Swift.Error>(
            _ number: CInt,
            _ body: (borrowing Kernel.Descriptor) throws(Failure) -> T
        ) throws(Failure) -> T {
            let descriptor = Kernel.Descriptor(_rawValue: number)
            let result: T
            do throws(Failure) {
                result = try body(descriptor)
            } catch {
                _ = descriptor.take()
                throw error
            }
            _ = descriptor.take()
            return result
        }

        @inline(__always)
        private static func perform<T, Failure: SystemCallError>(
            on number: CInt,
            blocking: Bool,
            where function: String = #function,
            _ body: (borrowing Kernel.Descriptor) throws(Failure) -> T
        ) throws -> T? {
            while true {
                do throws(Failure) {
                    return try Self.lend(number, body)
                } catch {
                    let code = error.number
                    if code == EINTR {
                        continue
                    }
                    if blocking, code == EWOULDBLOCK {
                        return nil
                    }
                    preconditionIsNotUnacceptableErrno(err: code, where: function)
                    throw IOError(errnoCode: code, reason: function)
                }
            }
        }

        @inline(__always)
        private static func transfer<Failure: SystemCallError>(
            on number: CInt,
            where function: String = #function,
            _ body: (borrowing Kernel.Descriptor) throws(Failure) -> Cardinal
        ) throws -> IOResult<Int> {
            guard let count = try Self.perform(on: number, blocking: true, where: function, body) else {
                return .wouldBlock(0)
            }
            return .processed(Int(bitPattern: count))
        }

        @inline(__always)
        private static func transferForbiddingEINVAL(
            on number: CInt,
            where function: String = #function,
            _ body: (borrowing Kernel.Descriptor) throws(Kernel.IO.Read.Error) -> Cardinal
        ) throws -> IOResult<Int> {
            while true {
                do throws(Kernel.IO.Read.Error) {
                    return .processed(Int(bitPattern: try Self.lend(number, body)))
                } catch {
                    let code = error.number
                    if code == EINTR {
                        continue
                    }
                    if code == EWOULDBLOCK {
                        return .wouldBlock(0)
                    }
                    preconditionIsNotUnacceptableErrnoForbiddingEINVAL(err: code, where: function)
                    throw IOError(errnoCode: code, reason: function)
                }
            }
        }

        @inline(__always)
        private static func storage(
            _ pointer: UnsafePointer<sockaddr>,
            _ size: Int
        ) -> (address: Kernel.Socket.Address.Storage, length: Kernel.Socket.Address.Length) {
            var storage = Kernel.Socket.Address.Storage()
            storage.withUnsafeMutableBytes { bytes, room in
                bytes.copyMemory(from: pointer, byteCount: min(size, Int(room)))
            }
            return (storage, Kernel.Socket.Address.Length(UInt(size)))
        }

        @inline(__always)
        private static func copy(
            _ name: (address: Kernel.Socket.Address.Storage, length: Kernel.Socket.Address.Length),
            to pointer: UnsafeMutablePointer<sockaddr>,
            _ length: UnsafeMutablePointer<socklen_t>
        ) {
            let size = socklen_t(clamping: UInt(name.length))
            name.address.withUnsafeBytes { bytes, room in
                UnsafeMutableRawPointer(pointer).copyMemory(
                    from: bytes,
                    byteCount: Int(min(size, room, length.pointee))
                )
            }
            length.pointee = size
        }
    }

    extension Posix {
        @inline(never)
        static func shutdown(descriptor: CInt, how: Shutdown) throws {
            let mode: Kernel.Socket.Shutdown.How =
                switch how {
                case .RD: .read
                case .WR: .write
                case .RDWR: .both
                }
            _ = try Self.perform(on: descriptor, blocking: false) {
                descriptor throws(Kernel.Socket.Shutdown.Error) in
                try Kernel.Socket.Shutdown.shutdown(descriptor, how: mode)
            }
        }

        @inline(never)
        static func close(descriptor: CInt) throws {
            do throws(Kernel.Close.Error) {
                try Kernel.Close.close(Kernel.Descriptor(_rawValue: descriptor))
            } catch {
                let code = error.number
                if code != EINTR {
                    preconditionIsNotUnacceptableErrnoOnClose(err: code, where: #function)
                    throw IOError(errnoCode: code, reason: "close")
                }
            }
        }

        @inline(never)
        static func bind(descriptor: CInt, ptr: UnsafePointer<sockaddr>, bytes: Int) throws {
            let name = Self.storage(ptr, bytes)
            _ = try Self.perform(on: descriptor, blocking: false) { descriptor throws(Kernel.Socket.Error) in
                try Kernel.Socket.Bind.bind(descriptor, address: name.address, length: name.length)
            }
        }

        @inline(never)
        static func socket(
            domain: NIOBSDSocket.ProtocolFamily,
            type: NIOBSDSocket.SocketType,
            protocolSubtype: NIOBSDSocket.ProtocolSubtype
        ) throws -> CInt {
            do throws(Kernel.Socket.Error) {
                return try Kernel.Socket.Create.create(
                    domain: .init(domain),
                    kind: .init(type),
                    protocol: CInt(protocolSubtype),
                    options: .none
                ).take()
            } catch {
                preconditionIsNotUnacceptableErrno(err: error.number, where: #function)
                throw IOError(errnoCode: error.number, reason: #function)
            }
        }

        @inline(never)
        static func setsockopt(
            socket: CInt,
            level: CInt,
            optionName: CInt,
            optionValue: UnsafeRawPointer,
            optionLen: socklen_t
        ) throws {
            _ = try Self.perform(on: socket, blocking: false) { descriptor throws(Kernel.Socket.Error) in
                try Kernel.Socket.Option.set(
                    descriptor,
                    level: .init(rawValue: level),
                    name: .init(rawValue: optionName),
                    from: UnsafeRawBufferPointer(start: optionValue, count: Int(optionLen))
                )
            }
        }

        @inline(never)
        static func getsockopt(
            socket: CInt,
            level: CInt,
            optionName: CInt,
            optionValue: UnsafeMutableRawPointer,
            optionLen: UnsafeMutablePointer<socklen_t>
        ) throws {
            let count = try Self.perform(on: socket, blocking: false) { descriptor throws(Kernel.Socket.Error) in
                try Kernel.Socket.Option.get(
                    descriptor,
                    level: .init(rawValue: level),
                    name: .init(rawValue: optionName),
                    into: UnsafeMutableRawBufferPointer(start: optionValue, count: Int(optionLen.pointee))
                )
            }
            optionLen.pointee = socklen_t(clamping: UInt(count!))
        }

        @inline(never)
        static func listen(descriptor: CInt, backlog: CInt) throws {
            _ = try Self.perform(on: descriptor, blocking: false) { descriptor throws(Kernel.Socket.Error) in
                try Kernel.Socket.Listen.listen(descriptor, backlog: .init(backlog))
            }
        }

        @inline(__always)
        static func accept(
            descriptor: CInt,
            options: Kernel.Socket.Options,
            where function: String = #function
        ) throws -> CInt? {
            try Self.perform(on: descriptor, blocking: true, where: function) {
                descriptor throws(Kernel.Socket.Error) in
                try Kernel.Socket.Accept.accept(descriptor, options: options).take()
            }
        }

        @inline(never)
        static func accept(
            descriptor: CInt,
            addr: UnsafeMutablePointer<sockaddr>?,
            len: UnsafeMutablePointer<socklen_t>?
        ) throws -> CInt? {
            guard let accepted = try Self.accept(descriptor: descriptor, options: .none, where: #function) else {
                return nil
            }
            if let addr, let len {
                do {
                    try Self.getpeername(socket: accepted, address: addr, addressLength: len)
                } catch {
                    try Self.close(descriptor: accepted)
                    throw error
                }
            }
            return accepted
        }

        @inline(never)
        static func connect(descriptor: CInt, addr: UnsafePointer<sockaddr>, size: socklen_t) throws -> Bool {
            let name = Self.storage(addr, Int(size))
            let start = try Self.perform(on: descriptor, blocking: false) { descriptor throws(Kernel.Socket.Error) in
                try Kernel.Socket.Connect.start(descriptor, address: name.address, length: name.length)
            }
            return start == .connected
        }

        @inline(never)
        static func getpeername(
            socket: CInt,
            address: UnsafeMutablePointer<sockaddr>,
            addressLength: UnsafeMutablePointer<socklen_t>
        ) throws {
            let name = try Self.perform(on: socket, blocking: false) { descriptor throws(Kernel.Socket.Error) in
                try Kernel.Socket.Name.peer(descriptor)
            }
            Self.copy(name!, to: address, addressLength)
        }

        @inline(never)
        static func getsockname(
            socket: CInt,
            address: UnsafeMutablePointer<sockaddr>,
            addressLength: UnsafeMutablePointer<socklen_t>
        ) throws {
            let name = try Self.perform(on: socket, blocking: false) { descriptor throws(Kernel.Socket.Error) in
                try Kernel.Socket.Name.local(descriptor)
            }
            Self.copy(name!, to: address, addressLength)
        }

        @inline(never)
        static func socketpair(
            domain: NIOBSDSocket.ProtocolFamily,
            type: NIOBSDSocket.SocketType,
            protocolSubtype: NIOBSDSocket.ProtocolSubtype,
            socketVector: UnsafeMutablePointer<CInt>?
        ) throws {
            do throws(Kernel.Socket.Error) {
                let pair = try Kernel.Socket.Pair.create(
                    domain: .init(domain),
                    kind: .init(type),
                    protocol: CInt(protocolSubtype),
                    options: .none
                )
                socketVector![0] = pair.first.take()
                socketVector![1] = pair.second.take()
            } catch {
                preconditionIsNotUnacceptableErrno(err: error.number, where: #function)
                throw IOError(errnoCode: error.number, reason: #function)
            }
        }

        static func setNonBlocking(socket: CInt) throws {
            do throws(Kernel.File.Control.Error) {
                try Self.lend(socket) { descriptor throws(Kernel.File.Control.Error) in
                    try Kernel.File.Control.set(descriptor, blocking: .disabled)
                }
            } catch {
                if error.number == EINVAL {
                    throw NIOFcntlFailedError()
                }
                preconditionIsNotUnacceptableErrno(err: error.number, where: #function)
                throw IOError(errnoCode: error.number, reason: #function)
            }
        }
    }

    extension Posix {
        @inline(never)
        static func read(
            descriptor: CInt,
            pointer: UnsafeMutableRawPointer,
            size: size_t
        ) throws -> IOResult<ssize_t> {
            try Self.transferForbiddingEINVAL(on: descriptor) { descriptor throws(Kernel.IO.Read.Error) in
                try Kernel.IO.Read.read(descriptor, into: UnsafeMutableRawBufferPointer(start: pointer, count: size))
            }
        }

        @inline(never)
        static func pread(
            descriptor: CInt,
            pointer: UnsafeMutableRawPointer,
            size: size_t,
            offset: off_t
        ) throws -> IOResult<ssize_t> {
            try Self.transferForbiddingEINVAL(on: descriptor) { descriptor throws(Kernel.IO.Read.Error) in
                try Kernel.IO.Read.pread(
                    descriptor,
                    into: UnsafeMutableRawBufferPointer(start: pointer, count: size),
                    at: Kernel.File.Offset(Int64(offset))
                )
            }
        }

        @inline(never)
        static func write(descriptor: CInt, pointer: UnsafeRawPointer, size: Int) throws -> IOResult<Int> {
            try Self.transfer(on: descriptor) { descriptor throws(Kernel.IO.Write.Error) in
                try Kernel.IO.Write.write(descriptor, from: UnsafeRawBufferPointer(start: pointer, count: size))
            }
        }

        @inline(never)
        static func pwrite(
            descriptor: CInt,
            pointer: UnsafeRawPointer,
            size: Int,
            offset: off_t
        ) throws -> IOResult<Int> {
            try Self.transfer(on: descriptor) { descriptor throws(Kernel.IO.Write.Error) in
                try Kernel.IO.Write.pwrite(
                    descriptor,
                    from: UnsafeRawBufferPointer(start: pointer, count: size),
                    at: Kernel.File.Offset(Int64(offset))
                )
            }
        }

        @inline(never)
        static func writev(descriptor: CInt, iovecs: UnsafeBufferPointer<IOVector>) throws -> IOResult<Int> {
            try iovecs.withMemoryRebound(to: Kernel.IO.Vector.Segment.self) { segments in
                try Self.transfer(on: descriptor) { descriptor throws(Kernel.IO.Write.Error) in
                    try Kernel.IO.Vector.write(descriptor, from: segments)
                }
            }
        }

        @inline(never)
        static func sendfile(descriptor: CInt, fd: CInt, offset: off_t, count: size_t) throws -> IOResult<Int> {
            var position = Kernel.File.Offset(Int64(offset))
            let size = Kernel.File.Size(Int64(count))
            let sent = try Self.perform(on: descriptor, blocking: true) { socket throws(Kernel.Socket.Error) in
                try Self.lend(fd) { file throws(Kernel.Socket.Error) in
                    try Kernel.Socket.Send.file(file, offset: &position, count: size, to: socket)
                }
            }
            guard let sent else {
                return .wouldBlock(0)
            }
            return .processed(Int(sent))
        }
    }

    extension Kernel.Socket.Message.Header {
        fileprivate init(_ header: msghdr) {
            self.init()
            self.name = .init(pointer: header.msg_name, length: .init(UInt(header.msg_namelen)))
            self.vectors = .init(
                pointer: UnsafeMutableRawPointer(header.msg_iov)?
                    .assumingMemoryBound(to: Kernel.IO.Vector.Segment.self),
                count: Cardinal(UInt(header.msg_iovlen))
            )
            self.control = .init(
                pointer: header.msg_control.map {
                    UnsafeMutableRawBufferPointer(start: $0, count: Int(header.msg_controllen))
                }
            )
            self.flags = .init(rawValue: header.msg_flags)
        }
    }

    extension Posix {
        @inline(never)
        static func recvmsg(
            descriptor: CInt,
            msgHdr: UnsafeMutablePointer<msghdr>,
            flags: CInt
        ) throws -> IOResult<ssize_t> {
            var header = Kernel.Socket.Message.Header(msgHdr.pointee)
            let result = try Self.transfer(on: descriptor) { descriptor throws(Kernel.Socket.Error) in
                try Kernel.Socket.Receive.message(descriptor, header: &header, options: .init(rawValue: flags))
            }
            if case .processed = result {
                msgHdr.pointee.msg_namelen = socklen_t(clamping: UInt(header.name.length))
                msgHdr.pointee.msg_controllen = numericCast(header.control.pointer?.count ?? 0)
                msgHdr.pointee.msg_flags = CInt(header.flags)
            }
            return result
        }

        @inline(never)
        static func sendmsg(
            descriptor: CInt,
            msgHdr: UnsafePointer<msghdr>,
            flags: CInt
        ) throws -> IOResult<ssize_t> {
            var header = Kernel.Socket.Message.Header(msgHdr.pointee)
            return try Self.transfer(on: descriptor) { descriptor throws(Kernel.Socket.Error) in
                try Kernel.Socket.Send.message(descriptor, header: &header, options: .init(rawValue: flags))
            }
        }

        #if os(Linux)
            @inline(never)
            static func sendmmsg(
                sockfd: CInt,
                msgvec: UnsafeMutablePointer<MMsgHdr>,
                vlen: CUnsignedInt,
                flags: CInt
            ) throws -> IOResult<Int> {
                let headers = UnsafeMutableBufferPointer(start: msgvec, count: Int(vlen))
                return try headers.withMemoryRebound(to: Kernel.Socket.Batch.Message.self) { messages in
                    try Self.transfer(on: sockfd) { descriptor throws(Kernel.Socket.Error) in
                        try Kernel.Socket.Batch.send(messages, on: descriptor, options: .init(rawValue: flags))
                    }
                }
            }

            @inline(never)
            static func recvmmsg(
                sockfd: CInt,
                msgvec: UnsafeMutablePointer<MMsgHdr>,
                vlen: CUnsignedInt,
                flags: CInt,
                timeout: UnsafeMutablePointer<timespec>?
            ) throws -> IOResult<Int> {
                precondition(timeout == nil, "NIO gives recvmmsg no time limit")
                let headers = UnsafeMutableBufferPointer(start: msgvec, count: Int(vlen))
                return try headers.withMemoryRebound(to: Kernel.Socket.Batch.Message.self) { messages in
                    try Self.transfer(on: sockfd) { descriptor throws(Kernel.Socket.Error) in
                        try Kernel.Socket.Batch.receive(messages, on: descriptor, options: .init(rawValue: flags))
                    }
                }
            }
        #endif
    }

#endif
