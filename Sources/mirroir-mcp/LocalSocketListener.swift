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
// ABOUTME: A Unix socket for this Mac's user alone: binds it in a private directory and hands over each connection.
// ABOUTME: Shared by the approval socket and the menu bar app's ask socket; both speak one JSON line per message.

import Darwin
import Foundation

/// Listens at `path`. Another user can neither reach the socket, whose directory is private, nor be answered.
final class LocalSocketListener: @unchecked Sendable {
    // @unchecked Sendable: `source` is under `lock`.

    let path: String
    private let accepts: DispatchQueue
    private let lock = NSLock()
    private var source: DispatchSourceRead?

    init(path: String, label: String) {
        self.path = path
        accepts = DispatchQueue(label: label)
    }

    /// Bind the socket. Connections wait until `accept`.
    ///
    /// - Throws: `ApprovalSocketError`: a path past the limit, a directory
    ///   that is not private, or a socket a running process already answers.
    func open() throws {
        var address = try ApprovalSocket.address(of: path)
        try Self.requirePrivateDirectory((path as NSString).deletingLastPathComponent)
        if FileManager.default.fileExists(atPath: path) {
            guard !ApprovalSocket.answers(at: path) else { throw ApprovalSocketError.inUse(path) }
            // Left by a process that is gone.
            unlink(path)
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw ApprovalSocketError.system(what: "socket", code: errno) }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(descriptor, SOMAXCONN) == 0 else {
            let code = errno
            close(descriptor)
            throw ApprovalSocketError.system(what: "bind", code: code)
        }
        // Not blocking, so one event takes every connection that waits.
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: accepts)
        source.setCancelHandler { close(descriptor) }
        lock.withLock { self.source = source }
    }

    /// Give each connection's descriptor to `handler`, which closes it. Called once, after `open`.
    func accept(_ handler: @escaping @Sendable (Int32) -> Void) {
        guard let source = lock.withLock({ source }) else { return }
        let listener = Int32(source.handle)
        source.setEventHandler {
            while Self.accept(from: listener, handler) {}
        }
        source.resume()
    }

    /// Stop listening and remove the socket. False when it was not open.
    @discardableResult
    func stop() -> Bool {
        let source = lock.withLock { () -> DispatchSourceRead? in
            defer { self.source = nil }
            return self.source
        }
        guard let source else { return false }
        source.cancel()
        unlink(path)
        return true
    }

    /// Take one waiting connection. False when none waits.
    private static func accept(from listener: Int32, _ handler: (Int32) -> Void) -> Bool {
        let descriptor = Darwin.accept(listener, nil, nil)
        guard descriptor >= 0 else { return errno == EINTR }
        // An accepted socket starts as its listener is: this one's reads block.
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) & ~O_NONBLOCK)
        var user: uid_t = 0
        var group: gid_t = 0
        guard getpeereid(descriptor, &user, &group) == 0, user == getuid() else {
            close(descriptor)
            return true
        }
        ApprovalSocket.ignoreBrokenPipe(descriptor)
        handler(descriptor)
        return true
    }

    /// The directory must be the user's alone, so no one else can reach the
    /// socket; it is made that way when it does not exist.
    private static func requirePrivateDirectory(_ directory: String) throws {
        if !FileManager.default.fileExists(atPath: directory) {
            do {
                try FileManager.default.createDirectory(
                    atPath: directory, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: Int(ApprovalSocket.privateDirectoryMode)])
            } catch {
                throw ApprovalSocketError.directoryNotPrivate(directory)
            }
        }
        try ApprovalSocket.requirePrivate(directory)
    }
}

/// One connection of a local socket. Any thread may write to it or end it; one thread reads it, with a
/// `LineReader`. The descriptor closes with the last reference, so no one ever uses a closed one.
class LocalSocketConnection: @unchecked Sendable {
    // @unchecked Sendable: `ended` is under `lock`, and a subclass keeps its own state under it too.

    let descriptor: Int32
    let lock = NSLock()
    private(set) var ended = false

    init(descriptor: Int32) { self.descriptor = descriptor }

    deinit { Darwin.close(descriptor) }

    /// Write `message` as one line.
    ///
    /// - Throws: `ApprovalSocketError.system` when the connection is over.
    func write<Message: Encodable>(_ message: Message) throws {
        try lock.withLock {
            guard !ended else { throw ApprovalSocketError.system(what: "write", code: EPIPE) }
            try ApprovalSocket.write(message, to: descriptor)
        }
    }

    /// End the connection: a read in progress returns, and the other end sees the end.
    func end() {
        lock.withLock {
            guard !ended else { return }
            ended = true
            shutdown(descriptor, SHUT_RDWR)
        }
    }

    /// Whether the other end closed the connection, with nothing left to read.
    var isClosedByPeer: Bool {
        var byte: UInt8 = 0
        return recv(descriptor, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0
    }
}
