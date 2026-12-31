// A sequence of file system operations in a new directory, with names that meet each other often.

import Foundation
import NIOCore
import _NIOFileSystem

struct Files {
    struct Step: Sendable {
        var operation: Int
        var path: String
        var other: String
        var count: Int
        var flag: Bool
    }

    var steps: [Step]

    private static let paths = ["a", "b", "d", "d/a", "d/b", "d/e/f", "l", "", ".", "n/x"]

    init(_ random: inout Random) {
        steps = []
        for _ in 0..<random.number(2...8) {
            steps.append(
                Step(
                    operation: random.number(0...11),
                    path: random.pick(Files.paths),
                    other: random.pick(Files.paths),
                    count: random.pick([0, 1, 5, 4096, 200_000]),
                    flag: random.chance(50)
                )
            )
        }
    }

    func use() throws -> String {
        let root = NSTemporaryDirectory() + "same-\(getpid()).files"
        try? FileManager.default.removeItem(atPath: root)
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let steps = steps
        return try waited {
            var seen: [String] = []
            for step in steps {
                do {
                    seen.append(try await Files.run(step, in: root))
                } catch let error as FileSystemError {
                    seen.append("failed \(error.code) \(Files.cause(of: error))")
                } catch {
                    seen.append("failed \(type(of: error))")
                }
            }
            return seen.joined(separator: " / ")
        }
    }

    // A file that a failed write leaves behind keeps its temporary name, whose last six characters no seed decides.
    private static func named(_ path: String, in root: String) -> String {
        path.replacingOccurrences(of: root, with: "$")
            .replacingOccurrences(of: #"\.tmp-(link-)?[A-Za-z0-9]{6}"#, with: ".tmp-$1*", options: .regularExpression)
    }

    private static func cause(of error: FileSystemError) -> String {
        switch error.cause {
        case let cause as FileSystemError: "\(cause.code) \(Files.cause(of: cause))"
        case let cause as FileSystemError.SystemCallError: "\(cause.systemCall) \(cause.errno.rawValue)"
        case let cause?: "\(type(of: cause))"
        case nil: ""
        }
    }

    private static func run(_ step: Step, in root: String) async throws -> String {
        let files = FileSystem.shared
        // An empty name is the directory itself, and a relative one would leave it.
        let path = FilePath(root + "/" + step.path)
        let other = FilePath(root + "/" + step.other)
        let permissions: FilePermissions = step.flag ? [.ownerReadWriteExecute] : [.ownerReadWriteExecute, .groupRead, .otherRead]
        let isRoot = ["", "."].contains(step.path)
        switch step.operation {
        case 0:
            try await files.createDirectory(at: path, withIntermediateDirectories: step.flag, permissions: permissions)
            return "made"
        case 1:
            let count = step.count
            let written = try await files.withFileHandle(
                forWritingAt: path,
                options: .newFile(replaceExisting: step.flag, permissions: permissions)
            ) { handle in
                try await handle.write(contentsOf: (0..<count).map { UInt8(truncatingIfNeeded: $0) }, toAbsoluteOffset: 0)
            }
            return "wrote \(written)"
        case 2:
            var read = try await files.withFileHandle(forReadingAt: path) { handle in
                try await handle.readToEnd(maximumSizeAllowed: .mebibytes(1))
            }
            let bytes = read.readBytes(length: read.readableBytes) ?? []
            return "read \(bytes.count):\(bytes.reduce(0 as UInt64) { $0 &* 31 &+ UInt64($1) })"
        case 3:
            // A directory copied into itself grows until a path is too long, at a depth that no seed decides.
            guard !isRoot, !(step.other + "/").hasPrefix(step.path + "/") else { return "kept" }
            try await files.copyItem(at: path, to: other)
            return "copied"
        case 4:
            guard !isRoot else { return "kept" }
            try await files.moveItem(at: path, to: other)
            return "moved"
        case 5:
            guard !isRoot else { return "kept" }
            let removed = try await files.removeItem(at: path, recursively: step.flag)
            return "removed \(removed)"
        case 6:
            try await files.createSymbolicLink(at: path, withDestination: other)
            return "linked"
        case 7:
            let destination = try await files.destinationOfSymbolicLink(at: path)
            return "points \(destination.string.replacingOccurrences(of: root, with: "$"))"
        case 8:
            guard let info = try await files.info(forFileAt: path, infoAboutSymbolicLink: step.flag) else { return "no file" }
            return "info \(info.type) \(info.permissions.rawValue) \(info.type == .regular ? info.size : 0)"
        case 9:
            let recursive = step.flag
            let entries = try await files.withDirectoryHandle(atPath: path) { handle in
                var entries: [String] = []
                for try await entry in handle.listContents(recursive: recursive) {
                    entries.append("\(Files.named(entry.path.string, in: root)) \(entry.type)")
                }
                return entries.sorted()
            }
            return "holds \(entries)"
        case 10:
            guard !isRoot, !["", "."].contains(step.other) else { return "kept" }
            try await files.replaceItem(at: path, withItemAt: other)
            return "replaced"
        default:
            let offset = Int64(step.count)
            try await files.withFileHandle(
                forReadingAndWritingAt: path,
                options: .modifyFile(createIfNecessary: step.flag)
            ) { handle in
                try await handle.replacePermissions(permissions)
                _ = try await handle.write(contentsOf: [1, 2, 3] as [UInt8], toAbsoluteOffset: offset)
            }
            return "changed"
        }
    }
}
