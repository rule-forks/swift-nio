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

#if os(Linux)

import NIOCore
import XCTest

@testable import NIOPosix

/// What NIO's callers see of a host name lookup that rule.codes' packages make, where Apple's tests do not reach.
final class ResolverForkTests: XCTestCase {
    func testAScopeAndAPortSurviveTheLookup() throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        defer {
            XCTAssertNoThrow(try group.syncShutdownGracefully())
        }

        let resolver = GetaddrinfoResolver(loop: group.next(), aiSocktype: .stream, aiProtocol: .tcp)
        let v4Future = resolver.initiateAQuery(host: "fe80::1%lo", port: 8080)
        let v6Future = resolver.initiateAAAAQuery(host: "fe80::1%lo", port: 8080)

        XCTAssertTrue(try v4Future.wait().isEmpty)
        let addresses = try v6Future.wait()
        guard case .some(.v6(let address)) = addresses.first else {
            return XCTFail("no IPv6 address: \(addresses)")
        }
        XCTAssertEqual(address.address.sin6_scope_id, 1)
        XCTAssertEqual(addresses.first?.port, 8080)
    }

    func testAFailedLookupCarriesTheSystemsCodeAndText() throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        defer {
            XCTAssertNoThrow(try group.syncShutdownGracefully())
        }

        let resolver = GetaddrinfoResolver(loop: group.next(), aiSocktype: .stream, aiProtocol: .tcp)
        let v4Future = resolver.initiateAQuery(host: "no-such-host.invalid", port: 80)
        let v6Future = resolver.initiateAAAAQuery(host: "no-such-host.invalid", port: 80)

        XCTAssertThrowsError(try v4Future.wait()) { error in
            guard let unknown = error as? SocketAddressError.UnknownHost else {
                return XCTFail("\(error)")
            }
            XCTAssertNotEqual(unknown.errorCode, 0)
            XCTAssertFalse(unknown.errorDescription.isEmpty)
        }
        XCTAssertThrowsError(try v6Future.wait())
    }
}

#endif
