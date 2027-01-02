/*
 * Copyright 2026 Async-IO.org
 *
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not
 * use this file except in compliance with the License. You may obtain a copy of
 * the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
 * WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
 * License for the specific language governing permissions and limitations under
 * the License.
 */
// ABOUTME: The approval socket as `mirroir-mcp auth approve` and doctor use it: connect, then one JSON line per message.
// ABOUTME: Also what both ends share: the socket's path and its limit, the address, and reading and writing a line.

import Darwin
import Foundation
import HelperLib

/// Why the approval socket could not be used. Each description names the fix or the cause.
enum ApprovalSocketError: LocalizedError, Equatable {
    case pathTooLong(path: String, limit: Int)
    case directoryNotPrivate(String)
    case inUse(String)
    case noServe(String)
    case system(what: String, code: Int32)
    /// A line that is not a message, or one past the size limit.
    case malformed
    /// The connection closed, or the time ran out, before an answer.
    case noAnswer

    var errorDescription: String? {
        switch self {
        case .pathTooLong(let path, let limit):
            return "The approval socket's path is \(path.utf8.count) bytes and the system takes at most \(limit): \(path)."
        case .directoryNotPrivate(let path):
            return "\(path) must belong to you and have mode 0700."
        case .inUse(let path):
            return "Another serve in public mode already answers at \(path)."
        case .noServe(let path):
            return "No serve in public mode is running on this Mac: nothing answers at \(path)."
        case .system(let what, let code):
            return "The approval socket failed (\(what), errno \(code))."
        case .malformed:
            return "The approval socket carried a line that is not a message."
        case .noAnswer:
            return "mirroir did not answer. What you asked may still be done: look at the list before you try again."
        }
    }
}

/// What both ends of the approval socket share.
enum ApprovalSocket {

    /// The socket's file name in the OAuth state directory.
    static let fileName = "approval.sock"

    private static let newline = UInt8(ascii: "\n")
    private static let readSize = 4_096

    /// The socket of the serve whose OAuth state is in `directory`.
    static func path(in directory: String) -> String {
        directory + "/" + fileName
    }

    /// The mode of a directory only its owner can open.
    static let privateDirectoryMode: mode_t = S_IRWXU

    /// Check that `directory`, when it exists, is this user's and no one else's to open.
    ///
    /// - Throws: `ApprovalSocketError.directoryNotPrivate`.
    static func requirePrivate(_ directory: String) throws {
        var info = stat()
        guard lstat(directory, &info) == 0 else {
            if errno == ENOENT { return }
            throw ApprovalSocketError.directoryNotPrivate(directory)
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              info.st_mode & (S_IRWXU | S_IRWXG | S_IRWXO) == privateDirectoryMode else {
            throw ApprovalSocketError.directoryNotPrivate(directory)
        }
    }

    /// The longest path a Unix socket address holds, in bytes, its closing zero left out.
    static var maxPathBytes: Int {
        MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1
    }

    /// The address of the socket at `path`.
    ///
    /// - Throws: `ApprovalSocketError.pathTooLong`.
    static func address(of path: String) throws -> sockaddr_un {
        let bytes = Array(path.utf8)
        guard bytes.count <= maxPathBytes else {
            throw ApprovalSocketError.pathTooLong(path: path, limit: maxPathBytes)
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    /// A stream socket connected to `path`, whose writes never raise SIGPIPE.
    ///
    /// - Throws: `ApprovalSocketError`: `.noServe` when nothing listens there.
    static func connect(to path: String) throws -> Int32 {
        var address = try address(of: path)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw ApprovalSocketError.system(what: "socket", code: errno) }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            let code = errno
            Darwin.close(descriptor)
            if code == ENOENT || code == ECONNREFUSED || code == ENOTSOCK || code == ENOTDIR {
                throw ApprovalSocketError.noServe(path)
            }
            throw ApprovalSocketError.system(what: "connect", code: code)
        }
        ignoreBrokenPipe(descriptor)
        return descriptor
    }

    /// Whether a serve answers at `path`. Sends nothing: a wait in progress is not disturbed.
    static func answers(at path: String) -> Bool {
        guard let descriptor = try? connect(to: path) else { return false }
        Darwin.close(descriptor)
        return true
    }

    /// A write to a closed peer fails with an error and raises no signal.
    static func ignoreBrokenPipe(_ descriptor: Int32) {
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// How long a read (`SO_RCVTIMEO`) or a write (`SO_SNDTIMEO`) may wait; 0 for no limit.
    static func setTimeout(_ option: Int32, on descriptor: Int32, seconds: Int) {
        var time = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, option, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Write `message` as one line.
    ///
    /// - Throws: `ApprovalSocketError.system` when the peer is gone or does not read.
    static func write<Message: Encodable>(_ message: Message, to descriptor: Int32) throws {
        let encoded: Data
        do {
            encoded = try JSONEncoder().encode(message)
        } catch {
            throw ApprovalSocketError.malformed
        }
        var bytes = Array(encoded)
        bytes.append(newline)
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw ApprovalSocketError.system(what: "write", code: errno) }
            sent += count
        }
    }

    /// Reads the lines of one connection. Not thread-safe: one reader per connection.
    struct LineReader {
        let descriptor: Int32
        /// A line longer than this ends the reading.
        let maxLineBytes: Int
        private var buffer: [UInt8] = []

        init(descriptor: Int32, maxLineBytes: Int) {
            self.descriptor = descriptor
            self.maxLineBytes = maxLineBytes
        }

        /// The next line decoded, or nil at the end of the connection (a read
        /// that fails or runs out of time is its end too).
        ///
        /// - Throws: `ApprovalSocketError.malformed` for a line past the limit or one that does not decode.
        mutating func next<Message: Decodable>(_ type: Message.Type) throws -> Message? {
            while true {
                if let end = buffer.firstIndex(of: ApprovalSocket.newline) {
                    let line = Data(buffer[..<end])
                    buffer.removeSubrange(...end)
                    guard line.count <= maxLineBytes, let message = try? JSONDecoder().decode(type, from: line) else {
                        throw ApprovalSocketError.malformed
                    }
                    return message
                }
                guard buffer.count <= maxLineBytes else { throw ApprovalSocketError.malformed }
                var chunk = [UInt8](repeating: 0, count: ApprovalSocket.readSize)
                let count = read(descriptor, &chunk, chunk.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return nil }
                buffer.append(contentsOf: chunk[..<count])
            }
        }
    }
}

/// The prompt's end of the approval socket at `path`.
struct ApprovalSocketClient: ApprovalChannelOpening {
    let path: String

    /// Ask serve to bring iPhone Mirroring back. Blocks until it answers: true when the iPhone is connected.
    ///
    /// - Throws: `ApprovalSocketError` when no serve answers.
    func connectPhone() throws -> Bool {
        let channel = try open()
        defer { channel.close() }
        try channel.send(.connectPhone)
        return try channel.receive() == .phone(connected: true)
    }

    func open() throws -> any ApprovalChannel {
        Channel(descriptor: try ApprovalSocket.connect(to: path))
    }

    /// One connection. `receive` is called from one thread; `send` and `close` from any.
    private final class Channel: LocalSocketConnection, ApprovalChannel, @unchecked Sendable {
        private var reader: ApprovalSocket.LineReader

        override init(descriptor: Int32) {
            reader = ApprovalSocket.LineReader(descriptor: descriptor,
                                               maxLineBytes: TimingConstants.oauthApprovalMaxReplyBytes)
            super.init(descriptor: descriptor)
        }

        func send(_ request: ApprovalRequest) throws { try write(request) }

        func receive() throws -> ApprovalReply? { try reader.next(ApprovalReply.self) }

        /// End the connection: a `receive` in progress returns nil.
        func close() { end() }
    }
}
