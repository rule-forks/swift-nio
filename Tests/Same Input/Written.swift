// Message heads, bodies and trailers that the encoders write.

import NIOCore
import NIOEmbedded
import NIOHTTP1

struct Written {
    var method: String
    var uri: String
    var code: Int
    var minor: Int
    var fields: [(String, String)]
    var bodies: [String]
    var trailers: [(String, String)]

    private static let names = ["Host", "Content-Length", "Transfer-Encoding", "Connection", "X-A", "x a", ""]
    private static let values = ["", "h", "3", "chunked", "close", "a b", " a ", "a\r\nb", "\u{e9}"]

    init(_ random: inout Random) {
        method = random.pick(["GET", "HEAD", "POST", "CONNECT", "FOO", ""])
        uri = random.pick(["/", "/a b", "*", "", "/a\r\n", "http://h/\u{e9}"])
        code = random.pick([100, 101, 200, 204, 304, 404, 599, 42, 999])
        minor = random.pick([0, 1, 1, 1, 2])
        fields = []
        for _ in 0..<random.number(0...3) { fields.append((random.pick(Written.names), random.pick(Written.values))) }
        bodies = []
        for _ in 0..<random.number(0...3) { bodies.append(random.pick(["", "a", "hello", String(repeating: "x", count: 300)])) }
        trailers = []
        if random.chance(25) { trailers.append((random.pick(Written.names), random.pick(Written.values))) }
    }

    var text: String { "\(method.debugDescription) \(uri.debugDescription) \(code) 1.\(minor) \(fields) \(bodies.map(\.count)) \(trailers)" }

    func request(isChecked: Bool = false) throws -> String {
        let channel = EmbeddedChannel()
        try channel.pipeline.syncOperations.addHandler(HTTPRequestEncoder())
        if isChecked { try channel.pipeline.syncOperations.addHandler(NIOHTTPRequestHeadersValidator()) }
        let version = HTTPVersion(major: 1, minor: minor)
        var head = HTTPRequestHead(version: version, method: HTTPMethod(rawValue: method), uri: uri)
        head.headers = HTTPHeaders(fields)
        return try written(channel, HTTPClientRequestPart.head(head), body: { .body(.byteBuffer($0)) }, end: { .end($0) })
    }

    func response(isChecked: Bool = false) throws -> String {
        let channel = EmbeddedChannel()
        try channel.pipeline.syncOperations.addHandler(HTTPResponseEncoder())
        if isChecked { try channel.pipeline.syncOperations.addHandler(NIOHTTPResponseHeadersValidator()) }
        let version = HTTPVersion(major: 1, minor: minor)
        var head = HTTPResponseHead(version: version, status: .init(statusCode: code))
        head.headers = HTTPHeaders(fields)
        return try written(channel, HTTPServerResponsePart.head(head), body: { .body(.byteBuffer($0)) }, end: { .end($0) })
    }

    private func written<Part: Sendable>(
        _ channel: EmbeddedChannel,
        _ head: Part,
        body: (ByteBuffer) -> Part,
        end: (HTTPHeaders?) -> Part
    ) throws -> String {
        var seen: [String] = []
        do {
            let parts = [head] + bodies.map { body(channel.allocator.buffer(string: $0)) } + [end(trailers.isEmpty ? nil : HTTPHeaders(trailers))]
            for part in parts {
                try channel.writeOutbound(part)
                var bytes: [UInt8] = []
                while let data = try channel.readOutbound(as: IOData.self) {
                    if case .byteBuffer(let buffer) = data { bytes += buffer.readableBytesView }
                }
                seen.append(String(decoding: bytes, as: UTF8.self).debugDescription)
            }
        } catch {
            _ = try? channel.finish()
            throw Refusal(given: seen, error: Failure(error))
        }
        _ = try? channel.finish()
        return seen.joined(separator: " / ")
    }
}
