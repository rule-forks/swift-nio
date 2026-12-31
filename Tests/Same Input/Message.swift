// An HTTP/1 message as it arrives: valid and damaged, cut into pieces at places from the seed.

import NIOCore
import NIOEmbedded
import NIOHTTP1

struct Message {
    var method: String
    var target: String
    var version: String
    var status: String
    var reason: String
    var fields: [String]
    var body: String
    var end: String
    // What follows the damaged bytes: nothing, until a cause completes a head with it.
    var tail = ""
    // A byte replaced or removed, in one line of the message, so that a cause that changes another line leaves it.
    var damage: [(line: Int, at: Int, byte: UInt8?)]
    var cuts: [Int]
    var isResponse: Bool
    var strategy: Int
    var isClosed: Bool

    private static let targets = [
        "/", "/a/b?c=d&e", "*", "http://host/p", "a:80", "/%41", "/%zz", "/a#b", "/\u{e9}", "", "//x", "/a b",
    ]
    private static let names = [
        "Host", "Content-Length", "Transfer-Encoding", "Connection", "Upgrade", "Set-Cookie", "X-A", "Expect", "",
        "Bad Name", "a:b",
    ]
    private static let values = [
        "", "h", "h ", " h\t", "a, b", "0", "3", "5", "+3", "3, 3", "chunked", "gzip, chunked", "chunked, gzip",
        "identity", "close", "keep-alive", "upgrade", "websocket", "100-continue", "\u{e9}", "a\u{1}b", "a\rb",
    ]

    private init(_ random: inout Random, isResponse: Bool) {
        self.isResponse = isResponse
        method = random.pick(["GET", "GET", "POST", "HEAD", "PUT", "OPTIONS", "CONNECT", "PATCH", "get", "FOO", "G T"])
        target = random.pick(Message.targets)
        version = random.pick([
            "HTTP/1.1", "HTTP/1.1", "HTTP/1.1", "HTTP/1.0", "HTTP/1.2", "HTTP/2.0", "HTTP/0.9", "HTTP/11", "http/1.1",
        ])
        status = random.pick(["200", "200", "204", "304", "101", "100", "103", "404", "500", "99", "099", "1000", "2x0"])
        reason = random.pick(["OK", "OK", "Not Found", "", "a b ", "\u{e9}", "a\u{1}"])
        fields = []
        for _ in 0..<random.number(0...4) {
            let name = random.chance(85) ? random.pick(Message.names.prefix(8)) : random.pick(Message.names)
            let gap = random.pick([": ", ": ", ":", " : ", ":  \t"])
            fields.append(name + gap + random.pick(Message.values))
        }
        if random.chance(3) { fields += ["Connection: close", "Connection: keep-alive"] }
        body = ""
        if random.chance(40) {
            if random.chance(50) {
                fields.append("Transfer-Encoding: chunked")
                for _ in 0..<random.number(0...3) {
                    let piece = random.pick(["a", "hello", "0123456789abcdef", "x\r\ny"])
                    let size = String(piece.utf8.count, radix: 16, uppercase: random.chance(30))
                    let extended = random.pick(["", "", "", "", ";a=b", " ", ";", " ;a=b", "; a = b", ";a=", ";;a"])
                    body += size + extended + "\r\n" + piece + "\r\n"
                }
                body += random.pick(["0\r\n\r\n", "0\r\n\r\n", "0\r\nX-T: 1\r\n\r\n", "0\r\n", "", "z\r\n", "0\r\n\n"])
            } else {
                body = random.pick(["", "abc", "hello", "GET / HTTP/1.1\r\n\r\n"])
                let length = random.chance(80) ? body.utf8.count : body.utf8.count + random.pick([-1, 1, 7])
                fields.append("Content-Length: \(max(0, length))")
            }
        }
        end = random.pick(["\r\n", "\r\n", "\r\n", "\r\n", "\r\n", "\r\n", "\n", "\r", ""])
        damage = []
        if random.chance(15) {
            for _ in 0..<random.number(1...3) {
                let byte: UInt8? = random.chance(30) ? nil : random.pick([0, 9, 10, 13, 32, 34, 58, 65, 127, 200])
                damage.append((line: random.number(0...7), at: random.number(0...40), byte: byte))
            }
        }
        cuts = []
        if random.chance(35) {
            for _ in 0..<random.number(1...5) { cuts.append(random.number(1...120)) }
        }
        strategy = random.number(0...2)
        isClosed = random.chance(60)
    }

    init(request random: inout Random) { self.init(&random, isResponse: false) }

    init(response random: inout Random) { self.init(&random, isResponse: true) }

    var head: String {
        let first = isResponse ? "\(version) \(status) \(reason)" : "\(method) \(target) \(version)"
        return ([first] + fields).joined(separator: "\r\n") + "\r\n"
    }

    var bytes: [UInt8] {
        let first = isResponse ? "\(version) \(status) \(reason)" : "\(method) \(target) \(version)"
        var lines = ([first] + fields).map { Array("\($0)\r\n".utf8) } + [Array(end.utf8), Array(body.utf8)]
        if body.isEmpty, fields.count % 2 == 1 { lines.append(Array("GET /next HTTP/1.1\r\n\r\n".utf8)) }
        for (line, at, byte) in damage where !lines[line % lines.count].isEmpty {
            let place = at % lines[line % lines.count].count
            if let byte { lines[line % lines.count][place] = byte } else { lines[line % lines.count].remove(at: place) }
        }
        return lines.flatMap { $0 } + Array(tail.utf8)
    }

    // The lines of `bytes` before the damage: the start line is the first.
    private var lineCount: Int { fields.count + (body.isEmpty && fields.count % 2 == 1 ? 4 : 3) }

    mutating func mendStartLine() {
        let count = lineCount
        damage.removeAll { $0.line % count == 0 }
    }

    var text: String {
        "\(String(decoding: bytes, as: UTF8.self).debugDescription) cuts \(cuts) strategy \(strategy) method \(method) closed \(isClosed)"
    }

    private var leftOver: RemoveAfterUpgradeStrategy {
        [.dropBytes, .fireError, .forwardBytes][strategy]
    }

    func read() throws -> String {
        let channel = EmbeddedChannel()
        var seen: [String] = []
        var failure: (any Error)?
        if isResponse {
            try channel.pipeline.syncOperations.addHandler(HTTPRequestEncoder())
            try channel.pipeline.syncOperations.addHandler(
                ByteToMessageHandler(HTTPResponseDecoder(leftOverBytesStrategy: leftOver, informationalResponseStrategy: strategy == 2 ? .forward : .drop))
            )
            let asked = HTTPMethod(rawValue: ["HEAD", "CONNECT"].contains(method) ? method : "GET")
            try channel.writeOutbound(HTTPClientRequestPart.head(.init(version: .http1_1, method: asked, uri: "/")))
        } else {
            try channel.pipeline.syncOperations.addHandler(ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: leftOver)))
        }

        func drain() throws {
            if isResponse {
                while let part = try channel.readInbound(as: HTTPClientResponsePart.self) { seen.append(Message.told(part)) }
            } else {
                while let part = try channel.readInbound(as: HTTPServerRequestPart.self) { seen.append(Message.told(part)) }
            }
        }

        var left = bytes[...]
        var places = cuts
        do {
            while !left.isEmpty, failure == nil {
                let size = places.isEmpty ? left.count : min(places.removeFirst(), left.count)
                var buffer = channel.allocator.buffer(capacity: size)
                buffer.writeBytes(left.prefix(size))
                left = left.dropFirst(size)
                try channel.writeInbound(buffer)
                try drain()
            }
            if isClosed {
                channel.pipeline.fireChannelInactive()
                try channel.throwIfErrorCaught()
            }
        } catch {
            failure = error
        }
        try drain()
        channel.embeddedEventLoop.run()
        do {
            try channel.throwIfErrorCaught()
        } catch {
            failure = failure ?? error
        }
        _ = try? channel.finish()
        let merged = Message.merged(seen)
        if let failure { throw Refusal(given: merged, error: Failure(failure)) }
        return merged.joined(separator: " / ")
    }

    // How a body is split into parts follows the pieces the bytes came in, so parts that follow each other are one.
    private static func merged(_ seen: [String]) -> [String] {
        var merged: [String] = []
        for part in seen {
            if part.hasPrefix("body "), let last = merged.last, last.hasPrefix("body ") {
                merged[merged.count - 1] = last + part.dropFirst(5)
            } else {
                merged.append(part)
            }
        }
        return merged
    }

    private static func told(_ part: HTTPServerRequestPart) -> String {
        switch part {
        case .head(let head):
            "request \(head.method.rawValue.debugDescription) \(head.uri.debugDescription) \(head.version.major).\(head.version.minor) "
                + "\(head.headers.map { "\($0.name.debugDescription)=\($0.value.debugDescription)" }) keep \(head.isKeepAlive)"
        case .body(let buffer): "body \(Array(buffer.readableBytesView))"
        case .end(let trailers): "end \(trailers.map { $0.map { "\($0.name)=\($0.value)" } } ?? [])"
        }
    }

    private static func told(_ part: HTTPClientResponsePart) -> String {
        switch part {
        case .head(let head):
            "response \(head.status.code) \(head.status.reasonPhrase.debugDescription) \(head.version.major).\(head.version.minor) "
                + "\(head.headers.map { "\($0.name.debugDescription)=\($0.value.debugDescription)" }) keep \(head.isKeepAlive)"
        case .body(let buffer): "body \(Array(buffer.readableBytesView))"
        case .end(let trailers): "end \(trailers.map { $0.map { "\($0.name)=\($0.value)" } } ?? [])"
        }
    }
}

// An error as its type and case. A type declared inside a function prints with its address, which is left out.
struct Failure: Error, CustomStringConvertible {
    let description: String

    init(_ error: any Error) {
        description = "\(type(of: error)) \(error)".split(separator: "$", omittingEmptySubsequences: false).enumerated()
            .map { $0.offset == 0 ? $0.element : $0.element.drop(while: \.isHexDigit) }.joined(separator: "$")
    }
}
