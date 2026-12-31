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

    /// One accepted connection. Its own state is under `lock` too.
    private final class Connection: LocalSocketConnection, @unchecked Sendable {
        /// The wait this connection holds, once it sent its first line.
        var waiter: ApprovalDesk.WaiterID?
        /// False once its owner typed `no`: the list it emptied is not pushed to it.
        var listing = true

        /// Write `reply`; on failure end the connection, so its reader sees the end.
        func send(_ reply: ApprovalReply) {
            do { try write(reply) } catch { end() }
        }
    }

    let path: String
    private let owner: ApprovalDesk.OwnerSide
    private let after: Timer
    /// Brings the iPhone back and says whether it is connected; nil until serve gives it.
    private var connectPhone: (@Sendable () -> Bool)?
    private let pushes = DispatchQueue(label: "mirroir.serve.approval.pushes")

    private let lock = NSLock()
    private var listener: LocalSocketListener?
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
    /// - Parameter connectPhone: Opens iPhone Mirroring, presses its Connect, and says whether it is connected.
    func start(connectPhone: (@Sendable () -> Bool)? = nil) throws {
        let listener = LocalSocketListener(path: path, label: "mirroir.serve.approval.accepts")
        try listener.open()
        lock.withLock {
            self.listener = listener
            self.connectPhone = connectPhone
        }
        owner.onChange { [weak self] in self?.changed($0) }
        listener.accept { [weak self] in self?.accept(Connection(descriptor: $0)) }
    }

    /// Stop answering, end every connection and remove the socket.
    func stop() {
        let (listener, open) = lock.withLock { () -> (LocalSocketListener?, [Connection]) in
            defer { self.listener = nil }
            return (self.listener, Array(connections.values))
        }
        guard let listener else { return }
        listener.stop()
        open.forEach { $0.end() }
    }

    // MARK: - Connections

    /// Serve `connection` on a thread of its own, unless too many are open.
    private func accept(_ connection: Connection) {
        let admitted = lock.withLock { () -> Bool in
            guard listener != nil, connections.count < TimingConstants.oauthApprovalMaxConnections else { return false }
            connections[ObjectIdentifier(connection)] = connection
            return true
        }
        guard admitted else { return }
        for option in [SO_SNDTIMEO, SO_RCVTIMEO] {
            ApprovalSocket.setTimeout(option, on: connection.descriptor,
                                      seconds: TimingConstants.oauthApprovalSocketTimeoutSeconds)
        }
        let thread = Thread { [weak self] in
            self?.serve(connection)
            _ = self?.lock.withLock { self?.connections.removeValue(forKey: ObjectIdentifier(connection)) }
            connection.end()
        }
        thread.name = "mirroir.serve.approval"
        thread.start()
    }

    /// Read `connection` to its end. Its first line must be `wait`, or
    /// `connectPhone`, which gets one answer; a connection that sends anything else, or nothing, gets no answer.
    private func serve(_ connection: Connection) {
        var reader = ApprovalSocket.LineReader(descriptor: connection.descriptor,
                                               maxLineBytes: TimingConstants.oauthApprovalMaxLineBytes)
        guard let first = try? reader.next(ApprovalRequest.self) else { return }
        if first == .connectPhone, let connectPhone = lock.withLock({ connectPhone }) {
            connection.send(.phone(connected: connectPhone()))
        }
        guard first == .wait else { return }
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
        ApprovalSocket.setTimeout(SO_RCVTIMEO, on: connection.descriptor, seconds: 0)
        let seconds = TimingConstants.oauthApprovalWaitSeconds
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
        // Requests stored before the wait began are listed now. Read on the push
        // queue, so a change pushed after this list is newer than it, and before
        // the owner is told the wait began: a request made after that is told
        // once, by its own push.
        pushes.sync { [owner] in
            let listed = owner.pending()
            connection.send(.waiting(seconds: seconds))
            if !listed.isEmpty { connection.send(.pending(listed)) }
        }
        // What may follow: any number of one-request refusals and choices, each answered by
        // the list `changed` pushes, then `no`. An approval comes from a
        // request's page, and `changed` tells this connection of it.
        var request = try? reader.next(ApprovalRequest.self)
        reading: while let next = request {
            switch next {
            case .refuse(let code): _ = owner.refuse(code: code, as: waiter)
            case .choose(let code, let rules): _ = owner.choose(rules, code: code, as: waiter)
            case .wait, .refuseAll, .connectPhone: break reading
            }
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
}
