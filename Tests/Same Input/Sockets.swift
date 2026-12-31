// Real sockets of this machine under the selector: a server echoes what a client writes, over TCP, a socket in the
// file system and datagrams; socket options are set and read back; addresses are made and names looked up.

import Foundation
import NIOCore
import NIOPosix

struct Sockets {
    var kind: Int
    var pieces: [Int]
    var option: Int
    var value: Int
    var host: String
    var port: Int
    var isHalfClosed: Bool

    init(_ random: inout Random) {
        kind = random.number(0...2)
        pieces = []
        for _ in 0..<random.number(1...4) { pieces.append(random.pick([1, 2, 100, 1400, 8192, 70000])) }
        option = random.number(0...4)
        value = random.pick([0, 1, 4096, 65536, -1])
        host = random.pick([
            "127.0.0.1", "::1", "10.1.2.3", "fe80::1", "::ffff:1.2.3.4", "1.2.3", "01.2.3.4", "localhost", "", "256.0.0.1",
            "1.2.3.4 ", "0.0.0.0", "::",
        ])
        port = random.pick([0, 1, 80, 65535])
        isHalfClosed = random.chance(40)
    }

    var text: String { "kind \(kind) pieces \(pieces) option \(option) value \(value) host \(host.debugDescription):\(port) half \(isHalfClosed)" }

    static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private final class Echo: ChannelInboundHandler, Sendable {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            context.writeAndFlush(data, promise: nil)
        }
    }

    private final class Datagrams: ChannelInboundHandler, Sendable {
        typealias InboundIn = AddressedEnvelope<ByteBuffer>
        typealias OutboundOut = AddressedEnvelope<ByteBuffer>

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            context.writeAndFlush(data, promise: nil)
        }
    }

    // Collects what arrives until what was sent is there, or the other side closes: the bytes of a stream, or the
    // number of datagrams, which the channel may cut short.
    private final class Collect<Inbound>: ChannelInboundHandler {
        typealias InboundIn = Inbound

        var bytes: [UInt8] = []
        var messages = 0
        var isDone = false
        var countsMessages = false
        let wanted: Int
        let done: EventLoopPromise<String>
        let take: (Inbound) -> ByteBuffer

        init(wanted: Int, done: EventLoopPromise<String>, take: @escaping (Inbound) -> ByteBuffer) {
            (self.wanted, self.done, self.take) = (wanted, done, take)
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            bytes += take(unwrapInboundIn(data)).readableBytesView
            messages += 1
            if (countsMessages ? messages : bytes.count) >= wanted { finish("all") }
        }

        func channelInactive(context: ChannelHandlerContext) { finish("closed") }

        func errorCaught(context: ChannelHandlerContext, error: any Error) { finish("error \(type(of: error))") }

        private func finish(_ how: String) {
            guard !isDone else { return }
            isDone = true
            let sum = bytes.reduce(0xCBF2_9CE4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
            done.succeed("\(how) \(bytes.count):\(sum)")
        }
    }

    private func address() -> String {
        do {
            let made = try SocketAddress(ipAddress: host, port: port)
            return "address \(made) \(made.protocol) \(made.port ?? -1) multicast \(made.isMulticast)"
        } catch {
            return "no address \(type(of: error))"
        }
    }

    private func looked() -> String {
        guard !host.isEmpty, host == "localhost" || !host.contains(where: \.isLetter) else { return "not looked up" }
        do {
            let found = try SocketAddress.makeAddressResolvingHost(host, port: port)
            // `localhost` names both loopbacks, and which of them the system gives first changes between calls.
            if host == "localhost" { return "found loopback \(["127.0.0.1", "::1"].contains(found.ipAddress)) \(found.port ?? -1)" }
            return "found \(found.protocol) \(found.ipAddress ?? "-") \(found.port ?? -1)"
        } catch {
            return "not found \(type(of: error))"
        }
    }

    private func options(of channel: any Channel) -> String {
        let chosen: (ChannelOptions.Types.SocketOption, Bool) =
            switch option {
            case 0: (ChannelOptions.socketOption(.so_reuseaddr), true)
            case 1: (ChannelOptions.socketOption(.so_keepalive), true)
            case 2: (ChannelOptions.tcpOption(.tcp_nodelay), true)
            case 3: (ChannelOptions.socketOption(.so_rcvbuf), false)
            default: (ChannelOptions.socketOption(.so_sndbuf), false)
            }
        do {
            try channel.setOption(chosen.0, value: ChannelOptions.Types.SocketOption.Value(value)).wait()
            let read = try channel.getOption(chosen.0).wait()
            return chosen.1 ? "option \(read != 0)" : "option \(read)"
        } catch {
            return "no option \(Sockets.told(error))"
        }
    }

    private static func told(_ error: any Error) -> String {
        if let error = error as? IOError { return "IOError \(error.errnoCode)" }
        return "\(type(of: error))"
    }

    private struct Told: Error, CustomStringConvertible {
        let description: String
    }

    func talk() throws -> String {
        var seen = [address(), looked()]
        do {
            seen += kind == 2 ? try datagrams() : try stream(isLocal: kind == 1)
        } catch {
            throw Refusal(given: seen, error: Told(description: Sockets.told(error)))
        }
        return seen.joined(separator: " / ")
    }

    private func buffers(_ allocator: ByteBufferAllocator, limit: Int) -> [ByteBuffer] {
        pieces.enumerated().map { place, count in
            var buffer = allocator.buffer(capacity: min(count, limit))
            buffer.writeBytes((0..<min(count, limit)).lazy.map { UInt8(truncatingIfNeeded: $0 &+ place) })
            return buffer
        }
    }

    private func stream(isLocal: Bool) throws -> [String] {
        let loop = Sockets.group.next()
        let path = NSTemporaryDirectory() + "same-\(getpid()).socket"
        let server = ServerBootstrap(group: loop)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(Echo()) } }
        let listening = try isLocal
            ? server.bind(unixDomainSocketPath: path, cleanupExistingSocketFile: true).wait()
            : server.bind(host: "127.0.0.1", port: 0).wait()
        defer {
            try? listening.close().wait()
            if isLocal { try? FileManager.default.removeItem(atPath: path) }
        }
        let done = loop.makePromise(of: String.self)
        let wanted = pieces.reduce(0, +)
        let client = ClientBootstrap(group: loop)
            .channelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(Collect<ByteBuffer>(wanted: wanted, done: done) { $0 })
                }
            }
        let connected = try isLocal ? client.connect(unixDomainSocketPath: path).wait() : client.connect(to: listening.localAddress!).wait()
        var seen = ["peer \(connected.remoteAddress?.protocol == listening.localAddress?.protocol)"]
        for buffer in buffers(connected.allocator, limit: 70000) { connected.write(buffer, promise: nil) }
        connected.flush()
        seen.append(try done.futureResult.wait())
        // Set after the bytes went through: a tiny buffer set before would stall them.
        seen.append(options(of: connected))
        if isHalfClosed {
            try connected.close(mode: .output).wait()
            seen.append("closed output")
        }
        try? connected.close().wait()
        seen.append("active \(connected.isActive)")
        return seen
    }

    private func datagrams() throws -> [String] {
        let loop = Sockets.group.next()
        let server = try DatagramBootstrap(group: loop)
            .channelInitializer { channel in channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(Datagrams()) } }
            .bind(host: "127.0.0.1", port: 0).wait()
        defer { try? server.close().wait() }
        let done = loop.makePromise(of: String.self)
        let count = pieces.count
        let client = try DatagramBootstrap(group: loop)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let collect = Collect<AddressedEnvelope<ByteBuffer>>(wanted: count, done: done) { $0.data }
                    collect.countsMessages = true
                    try channel.pipeline.syncOperations.addHandler(collect)
                }
            }
            .bind(host: "127.0.0.1", port: 0).wait()
        defer { try? client.close().wait() }
        var seen: [String] = []
        for buffer in buffers(client.allocator, limit: 8192) {
            client.write(AddressedEnvelope(remoteAddress: server.localAddress!, data: buffer), promise: nil)
        }
        client.flush()
        seen.append(try done.futureResult.wait())
        // Set after the datagrams arrived: a tiny buffer set before would drop them.
        seen.append(options(of: client))
        return seen
    }
}
