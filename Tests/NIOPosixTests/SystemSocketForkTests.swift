//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2026 the rule.codes project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

#if canImport(Darwin) || os(Linux)

#if os(Linux)
import CNIOLinux
#else
import CNIODarwin
#endif
import NIOCore
import XCTest

@testable import NIOPosix

/// What NIO's callers see of a system call that rule.codes' packages make, beside the C library's own answer,
/// where Apple's tests do not reach.
final class SystemSocketForkTests: XCTestCase {
    private func withListener(_ body: (CInt, SocketAddress) throws -> Void) throws {
        let listener = try Posix.socket(domain: .inet, type: .stream, protocolSubtype: .default)
        defer { XCTAssertNoThrow(try Posix.close(descriptor: listener)) }
        try SocketAddress(ipAddress: "127.0.0.1", port: 0).withSockAddr { address, size in
            try Posix.bind(descriptor: listener, ptr: address, bytes: size)
        }
        try Posix.listen(descriptor: listener, backlog: 8)
        try body(listener, try self.name(listener, Posix.getsockname))
    }

    private func name(
        _ socket: CInt,
        _ call: (CInt, UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<socklen_t>) throws -> Void
    ) throws -> SocketAddress {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutableBytes(of: &address) {
            try call(socket, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), &length)
        }
        XCTAssertEqual(length, socklen_t(MemoryLayout<sockaddr_in>.size))
        return SocketAddress(address)
    }

    func testAcceptedSocketNamesItsPeerAndIsInherited() throws {
        try self.withListener { listener, address in
            try Posix.setNonBlocking(socket: listener)
            XCTAssertNil(try Posix.accept(descriptor: listener, addr: nil, len: nil))
            let client = try Posix.socket(domain: .inet, type: .stream, protocolSubtype: .default)
            defer { XCTAssertNoThrow(try Posix.close(descriptor: client)) }
            XCTAssertTrue(
                try address.withSockAddr { try Posix.connect(descriptor: client, addr: $0, size: socklen_t($1)) }
            )
            var peer = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let accepted = try XCTUnwrap(
                withUnsafeMutableBytes(of: &peer) {
                    try Posix.accept(
                        descriptor: listener,
                        addr: $0.baseAddress!.assumingMemoryBound(to: sockaddr.self),
                        len: &length
                    )
                }
            )
            defer { XCTAssertNoThrow(try Posix.close(descriptor: accepted)) }
            XCTAssertEqual(SocketAddress(peer), try self.name(client, Posix.getsockname))
            XCTAssertEqual(try self.name(accepted, Posix.getpeername), SocketAddress(peer))
            for socket in [listener, client, accepted] {
                XCTAssertEqual(fcntl(socket, F_GETFD) & FD_CLOEXEC, 0)
            }
        }
    }

    func testErrorsKeepTheirNumberAndTheNameOfTheCall() throws {
        try self.withListener { listener, address in
            let second = try Posix.socket(domain: .inet, type: .stream, protocolSubtype: .default)
            defer { XCTAssertNoThrow(try Posix.close(descriptor: second)) }
            XCTAssertThrowsError(
                try address.withSockAddr { try Posix.bind(descriptor: second, ptr: $0, bytes: $1) }
            ) { error in
                XCTAssertEqual((error as? IOError)?.errnoCode, EADDRINUSE)
                XCTAssertTrue("\(error)".contains("bind(descriptor:ptr:bytes:)"), "\(error)")
            }
            XCTAssertThrowsError(try self.name(second, Posix.getpeername)) { error in
                XCTAssertEqual((error as? IOError)?.errnoCode, ENOTCONN)
            }
            XCTAssertThrowsError(try Posix.shutdown(descriptor: second, how: .WR)) { error in
                XCTAssertEqual((error as? IOError)?.errnoCode, ENOTCONN)
            }
        }
    }

    func testMessageIsReceivedWithTheFactsOfItsHeader() throws {
        var pair: [CInt] = [-1, -1]
        try Posix.socketpair(domain: .local, type: .datagram, protocolSubtype: .default, socketVector: &pair)
        defer {
            XCTAssertNoThrow(try Posix.close(descriptor: pair[0]))
            XCTAssertNoThrow(try Posix.close(descriptor: pair[1]))
        }
        try Posix.setNonBlocking(socket: pair[1])
        var bytes: [UInt8] = [1, 2, 3, 4, 5]
        XCTAssertEqual(try Posix.write(descriptor: pair[0], pointer: &bytes, size: 5), .processed(5))
        var room: [UInt8] = [0, 0, 0]
        try room.withUnsafeMutableBytes { room in
            var vector = iovec(iov_base: room.baseAddress, iov_len: room.count)
            try withUnsafeMutablePointer(to: &vector) { vector in
                var header = msghdr()
                header.msg_iov = vector
                header.msg_iovlen = 1
                XCTAssertEqual(try Posix.recvmsg(descriptor: pair[1], msgHdr: &header, flags: 0), .processed(3))
                XCTAssertNotEqual(header.msg_flags & CInt(truncatingIfNeeded: MSG_TRUNC), 0)
                XCTAssertEqual(header.msg_controllen, 0)
                XCTAssertEqual(try Posix.recvmsg(descriptor: pair[1], msgHdr: &header, flags: 0), .wouldBlock(0))
            }
        }
        XCTAssertEqual(room, [1, 2, 3])
    }

    func testDevicesAreThoseOfTheSystemInItsOrder() throws {
        var list: UnsafeMutablePointer<ifaddrs>?
        XCTAssertEqual(getifaddrs(&list), 0)
        defer { freeifaddrs(list) }
        var expected: [String] = []
        var next = list
        while let entry = next?.pointee {
            let address = entry.ifa_addr.flatMap { self.description($0) }
            let multicast = entry.ifa_flags & UInt32(IFF_MULTICAST) != 0
            expected.append(
                "\(String(cString: entry.ifa_name)) \(if_nametoindex(entry.ifa_name)) \(address ?? "-") \(multicast)"
            )
            next = entry.ifa_next
        }
        let devices = try System.enumerateDevices().map { device in
            "\(device.name) \(device.interfaceIndex) \(device.address?.ipAddress ?? "-") \(device.multicastSupported)"
        }
        XCTAssertEqual(devices, expected)
    }

    private func description(_ address: UnsafeMutablePointer<sockaddr>) -> String? {
        let bytes = UnsafeRawPointer(address)
        switch CInt(address.pointee.sa_family) {
        case AF_INET: return SocketAddress(bytes.load(as: sockaddr_in.self)).ipAddress
        case AF_INET6: return SocketAddress(bytes.load(as: sockaddr_in6.self)).ipAddress
        default: return nil
        }
    }
}

#endif
