// WebSocket frames read from bytes and written from values, and the key of the handshake.

import NIOCore
import NIOEmbedded
import NIOHTTP1
import NIOWebSocket

struct Frames {
    var bytes: [UInt8]
    var cuts: [Int]
    var maxFrameSize: Int
    var frames: [(first: UInt8, mask: [UInt8]?, count: Int, extra: Int)]
    var key: String?
    var protocolVersion: String?

    init(_ random: inout Random) {
        bytes = []
        for _ in 0..<random.number(1...3) {
            let first = UInt8(random.number(0...255))
            bytes.append(random.chance(60) ? (first & 0x80) | random.pick([0, 1, 2, 8, 9, 10] as [UInt8]) : first)
            let length = random.pick([0, 1, 5, 125, 126, 127, 200, 65535, 65536])
            let masked: UInt8 = random.chance(50) ? 0x80 : 0
            let form = random.pick([0, 0, 0, 1, 2])
            if length < 126, form == 0 {
                bytes.append(masked | UInt8(length))
            } else if length < 65536, form != 2 {
                bytes += [masked | 126, UInt8(length >> 8), UInt8(truncatingIfNeeded: length)]
            } else {
                bytes.append(masked | 127)
                bytes += (0..<8).map { UInt8(truncatingIfNeeded: length >> (8 * (7 - $0))) }
                if random.chance(5) { bytes[bytes.count - 8] = 0x80 }
            }
            if masked != 0 { bytes += (0..<4).map { _ in UInt8(random.number(0...255)) } }
            let given = random.chance(85) ? length : random.number(0...length)
            bytes += (0..<given).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        }
        if random.chance(10) { bytes.removeLast(min(bytes.count, random.number(1...5))) }
        cuts = []
        if random.chance(35) {
            for _ in 0..<random.number(1...6) { cuts.append(random.number(1...20)) }
        }
        maxFrameSize = random.pick([1 << 14, 1 << 14, 1 << 17, 100, 125, 126, Int(UInt32.max)])
        frames = []
        for _ in 0..<random.number(1...3) {
            let mask = random.chance(50) ? (0..<4).map { _ in UInt8(random.number(0...255)) } : nil
            let count = random.pick([0, 1, 125, 126, 65535, 65536, 7])
            frames.append((UInt8(random.number(0...255)), mask, count, random.chance(15) ? random.number(1...130) : 0))
        }
        key = random.chance(90) ? random.pick(["dGhlIHNhbXBsZSBub25jZQ==", "", "a", " x ", "AAAAAAAAAAAAAAAAAAAAAA==", "\u{e9}"]) : nil
        protocolVersion = random.chance(85) ? random.pick(["13", "13", "13", "8", "14", " 13", "13, 13"]) : nil
    }

    var text: String {
        "\(bytes.count) bytes beginning \(Array(bytes.prefix(16))) cuts \(cuts) limit \(maxFrameSize) written \(frames) key \(String(describing: key)) "
            + "version \(String(describing: protocolVersion))"
    }

    private static func told(_ buffer: ByteBuffer) -> String {
        let bytes = buffer.readableBytesView
        let sum = bytes.reduce(0xCBF2_9CE4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
        return "\(bytes.count):\(sum)"
    }

    func read() throws -> String {
        let channel = EmbeddedChannel()
        try channel.pipeline.syncOperations.addHandler(ByteToMessageHandler(WebSocketFrameDecoder(maxFrameSize: maxFrameSize)))
        var seen: [String] = []
        func drain() throws {
            while let frame = try channel.readInbound(as: WebSocketFrame.self) {
                seen.append(
                    "fin \(frame.fin) rsv \(frame.rsv1) \(frame.rsv2) \(frame.rsv3) opcode \(frame.opcode) mask \(String(describing: frame.maskKey.map { Array($0) })) "
                        + "data \(Frames.told(frame.data)) unmasked \(Frames.told(frame.unmaskedData))"
                )
            }
        }
        var left = bytes[...]
        var places = cuts
        do {
            while !left.isEmpty {
                let size = places.isEmpty ? left.count : min(places.removeFirst(), left.count)
                var buffer = channel.allocator.buffer(capacity: size)
                buffer.writeBytes(left.prefix(size))
                left = left.dropFirst(size)
                try channel.writeInbound(buffer)
                try drain()
            }
        } catch {
            try drain()
            _ = try? channel.finish()
            throw Refusal(given: seen, error: Failure(error))
        }
        _ = try? channel.finish()
        return seen.joined(separator: " / ")
    }

    func write() throws -> String {
        let channel = EmbeddedChannel()
        try channel.pipeline.syncOperations.addHandler(WebSocketFrameEncoder())
        var seen: [String] = []
        for frame in frames {
            var made = WebSocketFrame(data: channel.allocator.buffer(repeating: 0x5A, count: frame.count))
            made.fin = frame.first & 0x80 != 0
            made.rsv1 = frame.first & 0x40 != 0
            made.rsv2 = frame.first & 0x20 != 0
            made.rsv3 = frame.first & 0x10 != 0
            made.opcode = WebSocketOpcode(encodedWebSocketOpcode: frame.first & 0x0F) ?? .binary
            made.maskKey = frame.mask.flatMap { WebSocketMaskingKey($0) }
            if frame.extra > 0 { made.extensionData = channel.allocator.buffer(repeating: 0x33, count: frame.extra) }
            try channel.writeOutbound(made)
            var out = channel.allocator.buffer(capacity: 0)
            while var part = try channel.readOutbound(as: ByteBuffer.self) { out.writeBuffer(&part) }
            seen.append("\(Array(out.readableBytesView.prefix(14))) \(Frames.told(out))")
        }
        _ = try? channel.finish()
        return seen.joined(separator: " / ")
    }

    func accept() throws -> String {
        let upgrader = NIOWebSocketServerUpgrader(
            shouldUpgrade: { channel, _ in channel.eventLoop.makeSucceededFuture(HTTPHeaders()) },
            upgradePipelineHandler: { channel, _ in channel.eventLoop.makeSucceededFuture(()) }
        )
        var head = HTTPRequestHead(version: .http1_1, method: .GET, uri: "/")
        if let key { head.headers.add(name: "Sec-WebSocket-Key", value: key) }
        if let protocolVersion { head.headers.add(name: "Sec-WebSocket-Version", value: protocolVersion) }
        let channel = EmbeddedChannel()
        let answer = upgrader.buildUpgradeResponse(channel: channel, upgradeRequest: head, initialResponseHeaders: HTTPHeaders())
        channel.embeddedEventLoop.run()
        do {
            let headers = try answer.wait()
            _ = try? channel.finish()
            return "\(headers.map { "\($0.name)=\($0.value)" })"
        } catch {
            _ = try? channel.finish()
            throw Failure(error)
        }
    }
}
