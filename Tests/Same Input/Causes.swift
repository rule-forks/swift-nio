// The differences that the README lists, each as a change that takes its cause out of an input.

import Foundation

extension Case {
    static var causes: [(name: String, without: (Case) -> Case)] {
        [
        (
            "a request target that RFC 9112 refuses",
            { input in
                var input = input
                if ["/a#b", "/%zz", "/a b", "", "/\u{e9}"].contains(input.request.target) { input.request.target = "/" }
                if input.request.method == "CONNECT" { input.request.target = "a:80" }
                input.request.mendStartLine()
                return input
            }
        ),
        (
            "Transfer-Encoding in HTTP/1.0",
            { input in
                var input = input
                if input.request.version == "HTTP/1.0" && input.request.fields.contains(where: { $0.hasPrefix("Transfer-Encoding") }) {
                    input.request.version = "HTTP/1.1"
                }
                return input
            }
        ),
        (
            "a transfer coding that does not end in chunked",
            { input in
                var input = input
                // Damage can spoil the coding's name.
                let lines = String(decoding: input.request.bytes, as: UTF8.self).components(separatedBy: "\r\n")
                if lines.contains(where: { $0.hasPrefix("Transfer-Encoding:") && !Case.trimmed($0).hasSuffix("chunked") }) { input.request.damage = [] }
                input.request.fields.removeAll { field in
                    field.hasPrefix("Transfer-Encoding") && !Case.trimmed(field).hasSuffix("chunked")
                }
                return input
            }
        ),
        (
            "an absolute target of a scheme and a port",
            { input in
                var input = input
                if input.request.method != "CONNECT" && input.request.target == "a:80" { input.request.target = "/" }
                // A damaged `http://host/p` can be a URI of another scheme.
                input.request.mendStartLine()
                return input
            }
        ),
        (
            "whitespace around the semicolon of a chunk extension",
            { input in input.extended([" ;a=b", "; a = b"]) }
        ),
        (
            "a chunk extension that RFC 9112 does not produce",
            { input in input.extended([";a=", ";;a"]) }
        ),
        (
            "a minor version above 1",
            { input in
                var input = input
                if input.request.version == "HTTP/1.2" { input.request.version = "HTTP/1.1" }
                if input.response.version == "HTTP/1.2" { input.response.version = "HTTP/1.1" }
                return input
            }
        ),
        (
            "spaces after a field value",
            { input in
                var input = input
                // Damage can put a blank there again, or take away what stood after one.
                input.request.damage.removeAll { [nil, 9, 32].contains($0.byte) }
                input.response.damage.removeAll { [nil, 9, 32].contains($0.byte) }
                input.request.fields = input.request.fields.map(Case.trimmed)
                input.response.fields = input.response.fields.map(Case.trimmed)
                return input
            }
        ),
        (
            "a status code below 100",
            { input in
                var input = input
                if ["99", "099"].contains(input.response.status) { input.response.status = "200" }
                return input
            }
        ),
        (
            "length fields on a response that has no body",
            { input in
                var input = input
                let isBodiless = input.response.method == "HEAD" || ["100", "101", "103", "204", "304"].contains(input.response.status)
                if isBodiless && input.response.fields.contains(where: { $0.hasPrefix("Transfer-Encoding") }) {
                    input.response.fields.removeAll { $0.hasPrefix("Content-Length") }
                }
                return input
            }
        ),
        (
            "the connection kept after a response to HEAD without a length",
            { input in
                var input = input
                // Damage can spoil the name that framed the response, so the bytes are asked.
                let isFramed = String(decoding: input.response.bytes, as: UTF8.self).components(separatedBy: "\r\n").contains {
                    $0.hasPrefix("Content-Length:") || $0.hasPrefix("Transfer-Encoding:") && Case.trimmed($0).hasSuffix("chunked")
                }
                if input.response.method == "HEAD" && !isFramed { input.response.method = "GET" }
                return input
            }
        ),
        (
            "a Transfer-Encoding that is no list of codings",
            { input in
                var input = input
                // Damage can put an octet into the coding's name that no token holds.
                func isSpoiled(_ message: Message) -> Bool {
                    String(decoding: message.bytes, as: UTF8.self).components(separatedBy: "\r\n").contains { line in
                        line.hasPrefix("Transfer-Encoding:")
                            && line.dropFirst("Transfer-Encoding:".count).contains { !($0.isASCII && $0.isLetter) && !"-, \t".contains($0) }
                    }
                }
                if isSpoiled(input.request) { input.request.damage = [] }
                if isSpoiled(input.response) { input.response.damage = [] }
                input.response.fields.removeAll { $0.hasPrefix("Transfer-Encoding") && $0.contains("\u{e9}") }
                return input
            }
        ),
        (
            "an empty Transfer-Encoding line",
            { input in
                var input = input
                input.request.fields.removeAll { $0.hasPrefix("Transfer-Encoding") && Case.trimmed($0).hasSuffix(":") }
                input.response.fields.removeAll { $0.hasPrefix("Transfer-Encoding") && Case.trimmed($0).hasSuffix(":") }
                return input
            }
        ),
        (
            "chunked applied twice",
            { input in
                var input = input
                input.request.fields = Case.chunkedOnce(input.request.fields)
                input.response.fields = Case.chunkedOnce(input.response.fields)
                return input
            }
        ),
        (
            "close beside keep-alive in HTTP/1.0",
            { input in
                var input = input
                func mended(_ message: Message) -> [String] {
                    guard message.version == "HTTP/1.0", message.fields.contains(where: { $0.hasSuffix("close") }) else { return message.fields }
                    return message.fields.filter { !($0.hasPrefix("Connection") && $0.hasSuffix("keep-alive")) }
                }
                input.request.fields = mended(input.request)
                input.response.fields = mended(input.response)
                return input
            }
        ),
        (
            "a successful response to CONNECT",
            { input in
                var input = input
                if input.response.method == "CONNECT" { input.response.method = "GET" }
                return input
            }
        ),
        (
            "an error in a head that does not end",
            { input in
                var input = input
                input.request.end = "\r\n"
                input.response.end = "\r\n"
                if !input.request.damage.isEmpty { input.request.tail = "\r\n\r\n" }
                if !input.response.damage.isEmpty { input.response.tail = "\r\n\r\n" }
                return input
            }
        ),
        (
            "bytes after a refused switch in the same read",
            { input in
                var input = input
                if input.response.status == "101" { input.response.cuts = [(input.response.head + input.response.end).utf8.count] }
                return input
            }
        ),
        (
            "an empty method or field name in a checked message",
            { input in
                var input = input
                if input.written.method.isEmpty { input.written.method = "GET" }
                input.written.fields.removeAll { $0.0.isEmpty }
                input.written.trailers.removeAll { $0.0.isEmpty }
                return input
            }
        ),
        ("a session ID over 32 bytes", { input in input.changed { $0.session = min($0.session, 32) } }),
        ("an empty or odd list of cipher suites", { input in input.changed { $0.suites = [0x13, 1] } }),
        ("no compression method", { input in input.changed { $0.compression = [0] } }),
        (
            "a malformed extension",
            { input in
                input.changed {
                    $0.lies = [:]
                    $0.hasShortExtension = false
                    $0.hasByteAfterNames = false
                    $0.flip = nil
                }
            }
        ),
        (
            "a second host name or a malformed entry",
            { input in
                input.changed {
                    $0.names = [(0, $0.names.first?.host ?? "a")]
                    $0.hasShortName = false
                }
            }
        ),
        (
            "a host name that is empty or ends in a dot",
            { input in input.changed { $0.names = $0.names.map { ($0.kind, $0.host.isEmpty || $0.host.hasSuffix(".") ? "a" : $0.host) } } }
        ),
        ]
    }

    private static func trimmed(_ field: String) -> String {
        String(field.reversed().drop { $0 == " " || $0 == "\t" }.reversed())
    }

    // Each chunk-size line that ends in one of these gets the plain extension in its place.
    private func extended(_ extensions: [String]) -> Case {
        var input = self
        for written in extensions {
            input.request.body = input.request.body.replacingOccurrences(of: written + "\r\n", with: ";a=b\r\n")
            input.response.body = input.response.body.replacingOccurrences(of: written + "\r\n", with: ";a=b\r\n")
        }
        return input
    }

    // Of the lines that name `chunked`, the last that ends in it stays.
    private static func chunkedOnce(_ fields: [String]) -> [String] {
        func names(_ field: String) -> Bool { field.hasPrefix("Transfer-Encoding") && field.contains("chunked") }
        guard let last = fields.lastIndex(where: { names($0) && trimmed($0).hasSuffix("chunked") }) else { return fields }
        return fields.enumerated().filter { $0.offset == last || !names($0.element) }.map(\.element)
    }

    private func changed(_ change: (inout Hello) -> Void) -> Case {
        var input = self
        change(&input.hello)
        return input
    }
}
