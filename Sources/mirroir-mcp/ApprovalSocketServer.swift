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
// ABOUTME: Serve's end of the approval socket: a Unix socket in the private OAuth directory, for this Mac's user alone.
// ABOUTME: A connection is a wait: while it is open requests may be stored, and when it closes none stays waiting.

import Darwin
import Foundation
import HelperLib

/// Listens on the approval socket and gives each connection the desk's owner
/// side. No network listener reaches this type: the codes it sends reach a
/// process of this Mac's user and nothing else, and only such a process can
/// open the wait that lets a request be stored at all.
final class ApprovalSocketServer: @unchecked Sendable {
    // @unchecked Sendable: every mutable property is under `lock`.

    /// Runs a closure once, later. The real one is a dispatch timer; a test fires it by hand.
    typealias Timer = @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void

    /// One accepted connection. Only its reader thread closes the descriptor;
    /// everyone else ends it with `shutdown`, under `lock`.
    private final class Connection: @unchecked Sendable {
        let descriptor: Int32
        let lock = NSLock()
        var ended = false
        /// The wait this connection holds, once it sent its first line.
        var waiter: ApprovalDesk.WaiterID?
        /// False once its owner typed `no`: the list it emptied is not pushed to it.
        var listing = true

        init(descriptor: Int32) {
            self.descriptor = descriptor
        }

        /// Write `reply`; on failure end the connection, so its reader sees the end.
        func send(_ reply: ApprovalReply) {
            lock.withLock {
                guard !ended else { return }
                do {
                    try ApprovalSocket.write(reply, to: descriptor)
                } catch {
                    ended = true
                    shutdown(descriptor, SHUT_RDWR)
                }
            }
        }

        func end() {
            lock.withLock {
                guard !ended else { return }
                ended = true
                shutdown(descriptor, SHUT_RDWR)
            }
        }
    }

    let path: String
    private let owner: ApprovalDesk.OwnerSide
    private let after: Timer
    private let pushes = DispatchQueue(label: "mirroir.serve.approval.pushes")
    private let accepts = DispatchQueue(label: "mirroir.serve.approval.accepts")

    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var connections: [ObjectIdentifier: Connection] = [:]

    /// - Parameters:
    ///   - path: The socket's path (`ApprovalSocket.path(in:)`).
    ///   - owner: The desk's owner side. This server is its only holder.
    ///   - after: Ends a wait that ran its whole time.
    init(path: String, owner: ApprovalDesk.OwnerSide,
         after: @escaping Timer = { delay, work in DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: work) }) {
        self.path = path
        self.owner = owner
        self.after = after
    }

    /// Bind the socket and start answering.
    ///
    /// - Throws: `ApprovalSocketError`: a path past the limit, a directory
    ///   that is not private, or a socket a running serve already answers.
    func start() throws {
        var address = try ApprovalSocket.address(of: path)
        try Self.requirePrivateDirectory((path as NSString).deletingLastPathComponent)
        if FileManager.default.fileExists(atPath: path) {
            guard !ApprovalSocket.answers(at: path) else { throw ApprovalSocketError.inUse(path) }
            // Left by a serve that is gone.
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
        source.setEventHandler { [weak self] in
            while self?.accept(from: descriptor) == true {}
        }
        source.setCancelHandler { close(descriptor) }
        lock.withLock { self.source = source }
        owner.onChange { [weak self] in self?.changed($0) }
        source.resume()
    }

    /// Stop answering, end every connection and remove the socket.
    func stop() {
        let (source, open) = lock.withLock { () -> (DispatchSourceRead?, [Connection]) in
            defer { self.source = nil }
            return (self.source, Array(connections.values))
        }
        guard let source else { return }
        source.cancel()
        open.forEach { $0.end() }
        unlink(path)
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

    // MARK: - Connections

    /// Take one waiting connection. False when none waits.
    private func accept(from listener: Int32) -> Bool {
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
        let connection = Connection(descriptor: descriptor)
        let admitted = lock.withLock { () -> Bool in
            guard source != nil, connections.count < TimingConstants.oauthApprovalMaxConnections else { return false }
            connections[ObjectIdentifier(connection)] = connection
            return true
        }
        guard admitted else {
            close(descriptor)
            return true
        }
        ApprovalSocket.ignoreBrokenPipe(descriptor)
        Self.setTimeout(SO_SNDTIMEO, on: descriptor, seconds: TimingConstants.oauthApprovalSocketTimeoutSeconds)
        Self.setTimeout(SO_RCVTIMEO, on: descriptor, seconds: TimingConstants.oauthApprovalSocketTimeoutSeconds)
        let thread = Thread { [weak self] in
            self?.serve(connection)
            _ = self?.lock.withLock { self?.connections.removeValue(forKey: ObjectIdentifier(connection)) }
            connection.end()
            close(descriptor)
        }
        thread.name = "mirroir.serve.approval"
        thread.start()
        return true
    }

    /// Read `connection` to its end. Its first line must be `wait`; a
    /// connection that sends anything else, or nothing, gets no answer.
    private func serve(_ connection: Connection) {
        var reader = ApprovalSocket.LineReader(descriptor: connection.descriptor,
                                               maxLineBytes: TimingConstants.oauthApprovalMaxLineBytes)
        guard let first = try? reader.next(ApprovalRequest.self), first == .wait else { return }
        let waiter: ApprovalDesk.WaiterID
        switch owner.enter() {
        case .busy:
            connection.send(.busy)
            return
        case .waiting(let entered):
            waiter = entered
        }
        defer { owner.leave(waiter) }
        connection.lock.withLock { connection.waiter = waiter }
        // The wait itself has no read timeout: its own time limit ends it.
        Self.setTimeout(SO_RCVTIMEO, on: connection.descriptor, seconds: 0)
        let seconds = TimingConstants.oauthApprovalWaitSeconds
        connection.send(.waiting(seconds: seconds))
        // Requests stored before the wait began are listed now. Read on the push
        // queue, so a change pushed after this list is newer than it.
        pushes.sync { [owner] in
            let listed = owner.pending()
            if !listed.isEmpty { connection.send(.pending(listed)) }
        }
        after(TimeInterval(seconds)) { [owner, pushes] in
            // As for `no`: the list the time limit empties is not pushed, and
            // its answer goes through the push queue, behind an approval a
            // page sent just before. That approval is told and ends the
            // connection; the time limit is then not sent.
            connection.lock.withLock { connection.listing = false }
            owner.leave(waiter)
            pushes.sync {
                connection.send(.timeLimit)
                connection.end()
            }
        }
        // What may follow: any number of one-request refusals, each answered by
        // the list `changed` pushes, then `no`. An approval comes from a
        // request's page, and `changed` tells this connection of it.
        var request = try? reader.next(ApprovalRequest.self)
        while case .refuse(let code)? = request {
            _ = owner.refuse(code: code, as: waiter)
            request = try? reader.next(ApprovalRequest.self)
        }
        guard request == .refuseAll else { return }
        // Its answer is the last line: the emptied list is not pushed to it
        // first. The answer goes through the push queue, behind an approval a
        // page sent just before `no`: that approval is told and ends the
        // connection, and the answer to `no` is then not sent.
        connection.lock.withLock { connection.listing = false }
        let reply = owner.refuseAll(as: waiter)
        pushes.sync { connection.send(reply) }
    }

    /// The waiting requests changed, or a page approved its request: tell the connection that waits. Sent from its own queue, so a terminal that
    /// does not read never holds a request's thread.
    private func changed(_ change: ApprovalDesk.Change) {
        // The list as it is now, read before the push is queued: read later, an
        // approval queued behind it could empty it first.
        var listed: [ApprovalSummary] = []
        if case .list = change { listed = owner.pending() }
        pushes.async { [weak self] in
            guard let self else { return }
            let waiting = lock.withLock { Array(connections.values) }
            for connection in waiting {
                let (current, listing) = connection.lock.withLock { () -> (ApprovalDesk.WaiterID?, Bool) in
                    (connection.ended ? nil : connection.waiter, connection.listing)
                }
                guard let current else { continue }
                switch change {
                case .list:
                    if listing { connection.send(.pending(listed)) }
                case .approved(let waiter, let clientName, let nameIsVerified, let returnsTo, let address)
                    where waiter == current:
                    connection.send(.approved(clientName: clientName, nameIsVerified: nameIsVerified,
                                              returnsTo: returnsTo, address: address))
                    connection.end()
                case .approved:
                    continue
                }
            }
        }
    }

    private static func setTimeout(_ option: Int32, on descriptor: Int32, seconds: Int) {
        var time = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, option, &time, socklen_t(MemoryLayout<timeval>.size))
    }
}
