// A TLS ClientHello as `SNIHandler` reads it, laid out by hand so that every length can be wrong.

import NIOCore
import NIOEmbedded
import NIOTLS

struct Hello {
    var names: [(kind: UInt8, host: String)]
    var hasShortName: Bool
    var hasVersions: Bool
    var hasNames: Bool
    var hasByteAfterNames: Bool
    var hasGrease: Bool
    var hasShortExtension: Bool
    var session: Int
    var suites: [UInt8]
    var compression: [UInt8]
    var hasExtensions: Bool
    var type: UInt8
    var content: UInt8
    var major: UInt8
    // By the place of a length in the hello: how far it is wrong.
    var lies: [Int: Int]
    var cut: Int
    var flip: (at: Int, byte: UInt8)?
    var cuts: [Int]

    private static let lengths = 9

    init(_ random: inout Random) {
        names = []
        for _ in 0..<(random.chance(90) ? 1 : random.pick([0, 2])) {
            let host = random.pick(["example.com", "a", "example.com.", "", "xn--bcher-kva.de", "a b", "A.B", "1.2.3.4", "\u{e9}.de"])
            names.append((random.chance(92) ? 0 : 7, host))
        }
        hasShortName = random.chance(4)
        hasVersions = random.chance(30)
        hasNames = random.chance(92)
        hasByteAfterNames = random.chance(3)
        hasGrease = random.chance(20)
        hasShortExtension = random.chance(3)
        session = random.chance(90) ? random.pick([0, 32]) : random.pick([1, 33])
        suites = random.chance(92) ? [0x13, 1, 0x13, 2] : random.pick([[], [0x13]])
        compression = random.chance(95) ? [0] : []
        hasExtensions = random.chance(95)
        type = random.chance(97) ? 1 : 2
        content = random.chance(97) ? 22 : 23
        major = random.chance(97) ? 3 : 2
        lies = [:]
        for place in 0..<Hello.lengths where random.chance(2) { lies[place] = random.pick([-2, -1, 1, 2]) }
        cut = random.chance(5) ? random.number(1...8) : 0
        flip = random.chance(4) ? (random.number(0...200), UInt8(random.number(0...255))) : nil
        cuts = []
        if random.chance(30) {
            for _ in 0..<random.number(1...4) { cuts.append(random.number(1...30)) }
        }
    }

    private func vector(_ place: Int, _ width: Int, _ content: [UInt8]) -> [UInt8] {
        let count = max(0, content.count + lies[place, default: 0])
        return (0..<width).map { UInt8(truncatingIfNeeded: count >> (8 * (width - 1 - $0))) } + content
    }

    var bytes: [UInt8] {
        var entries: [UInt8] = []
        for name in names { entries += [name.kind] + vector(0, 2, Array(name.host.utf8)) }
        if hasShortName { entries += [0, 0] }
        var extensions: [UInt8] = []
        if hasVersions { extensions += [0, 0x2b] + vector(1, 2, [2, 3, 4]) }
        if hasNames {
            var list = vector(2, 2, entries)
            if hasByteAfterNames { list.append(0) }
            extensions += [0, 0] + vector(3, 2, list)
        }
        if hasGrease { extensions += [0x0a, 0x0a] + vector(4, 2, []) }
        if hasShortExtension { extensions += [0, 5, 0] }

        var body: [UInt8] = [3, 3] + (0..<32).map { UInt8($0) }
        body += vector(5, 1, [UInt8](repeating: 1, count: session))
        body += vector(6, 2, suites)
        body += vector(7, 1, compression)
        if hasExtensions { body += vector(8, 2, extensions) }

        var bytes = [content, major, 1]
        let message = [type, 0, UInt8(truncatingIfNeeded: body.count >> 8), UInt8(truncatingIfNeeded: body.count)] + body
        bytes += [UInt8(truncatingIfNeeded: message.count >> 8), UInt8(truncatingIfNeeded: message.count)] + message
        bytes.removeLast(min(bytes.count, cut))
        if let flip, !bytes.isEmpty { bytes[flip.at % bytes.count] = flip.byte }
        return bytes
    }

    final class Told {
        var results: [String] = []
    }

    func read() throws -> String {
        let channel = EmbeddedChannel()
        let told = Told()
        let loop = channel.eventLoop
        try channel.pipeline.syncOperations.addHandler(
            ByteToMessageHandler(
                SNIHandler { result in
                    told.results.append("\(result)")
                    return loop.makeSucceededFuture(())
                }
            )
        )
        var left = bytes[...]
        var places = cuts
        while !left.isEmpty, told.results.isEmpty {
            let size = places.isEmpty ? left.count : min(places.removeFirst(), left.count)
            var buffer = channel.allocator.buffer(capacity: size)
            buffer.writeBytes(left.prefix(size))
            left = left.dropFirst(size)
            try channel.writeInbound(buffer)
        }
        channel.embeddedEventLoop.run()
        _ = try? channel.finish(acceptAlreadyClosed: true)
        return told.results.joined(separator: " / ")
    }
}
