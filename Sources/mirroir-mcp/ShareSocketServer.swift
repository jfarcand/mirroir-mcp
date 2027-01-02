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
// ABOUTME: Answers share.sock: one request per connection, and for those that watch, each change until they close.
// ABOUTME: A guest's or a browser's code works for as long as the connection that shows it is open, and no longer.

import Darwin
import Foundation
import HelperLib

/// Only a process of this Mac's user reaches it, so it may show codes and make links.
final class ShareSocketServer: @unchecked Sendable {
    // @unchecked Sendable: every mutable property is under `lock`.

    /// What an open connection is told of, and how to draw it. Used on `pushes` alone.
    private final class Connection: LocalSocketConnection, @unchecked Sendable {
        /// Draws what to send now; nil when nothing changed.
        var draw: (() -> ShareReply?)?
    }

    static let fileName = "share.sock"

    /// The socket of the serve whose shares are in `directory`.
    static func path(in directory: String) -> String { directory + "/" + fileName }

    let path: String
    private let service: ShareOwnerService
    /// Everything pushed goes through it, so a change is never sent before the list it changes.
    private let pushes = DispatchQueue(label: "mirroir.serve.share.pushes")

    private let lock = NSLock()
    private var listener: LocalSocketListener?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var pushIsQueued = false

    init(directory: String, service: ShareOwnerService) {
        path = Self.path(in: directory)
        self.service = service
    }

    /// Bind the socket and start answering.
    ///
    /// - Throws: `ApprovalSocketError`, as the approval socket.
    func start() throws {
        let listener = LocalSocketListener(path: path, label: "mirroir.serve.share.accepts")
        try listener.open()
        lock.withLock { self.listener = listener }
        service.engine.onChange { [weak self] in self?.queuePush() }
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

    private func accept(_ connection: Connection) {
        for option in [SO_SNDTIMEO, SO_RCVTIMEO] {
            ApprovalSocket.setTimeout(option, on: connection.descriptor,
                                      seconds: TimingConstants.oauthApprovalSocketTimeoutSeconds)
        }
        let (isOpen, hasPlace) = lock.withLock { () -> (Bool, Bool) in
            guard listener != nil else { return (false, false) }
            guard connections.count < TimingConstants.sharingMaxSocketConnections else { return (true, false) }
            connections[ObjectIdentifier(connection)] = connection
            return (true, true)
        }
        guard hasPlace else {
            if isOpen { try? connection.write(ShareReply.busy) }
            return connection.end()
        }
        let thread = Thread { [weak self] in
            self?.serve(connection)
            self?.lock.withLock { _ = self?.connections.removeValue(forKey: ObjectIdentifier(connection)) }
            connection.end()
        }
        thread.name = "mirroir.serve.share"
        thread.start()
    }

    private func serve(_ connection: Connection) {
        var reader = ApprovalSocket.LineReader(descriptor: connection.descriptor,
                                               maxLineBytes: TimingConstants.oauthApprovalMaxLineBytes)
        guard let request = try? reader.next(ShareRequest.self) else { return }
        switch request {
        case .watch:
            var last: SharingView?
            show(on: connection, until: &reader) { [service] in
                let view = service.view()
                guard view.differs(from: last) else { return nil }
                last = view
                return .view(view)
            }
        case .admit(let share):
            let desk = service.engine.desk
            guard service.engine.registry.share(share) != nil else { return send(.gone, on: connection) }
            let window = desk.open(share)
            defer { desk.close(window) }
            showChanges(on: connection, until: &reader) { [registry = service.engine.registry] in
                guard registry.share(share) != nil else { return .gone }
                return .admission(desk.shown(in: window).map {
                    ShownGuestCode(waiting: $0.waiting, mark: $0.mark, code: GuestCode.display($0.code),
                                   wrongCodes: $0.wrongCodes)
                })
            }
        case .signIns:
            let desk = service.signIn.desk
            let window = desk.open()
            defer { desk.close(window) }
            showChanges(on: connection, until: &reader) {
                .signIns(desk.shown(in: window).map {
                    ShownSignIn(waiting: $0.waiting, code: ApprovalCode.display($0.code))
                })
            }
        case .list, .events, .share, .newLink, .moreTime, .end, .endAll, .refuse, .refuseSignIn, .signOut, .signOutAll:
            send(service.perform(request), on: connection)
        }
    }

    private func send(_ reply: ShareReply, on connection: Connection) { try? connection.write(reply) }

    /// As `show`, sending what `draw` gives only when it is not what was sent last.
    private func showChanges(on connection: Connection, until reader: inout ApprovalSocket.LineReader,
                             _ draw: @escaping () -> ShareReply) {
        var last: ShareReply?
        show(on: connection, until: &reader) {
            let reply = draw()
            guard reply != last else { return nil }
            last = reply
            return reply
        }
    }

    /// Send what `draw` gives now and after each change, until the other end closes.
    private func show(on connection: Connection, until reader: inout ApprovalSocket.LineReader,
                      _ draw: @escaping () -> ShareReply?) {
        // It may watch for days: only its writes have a time limit.
        ApprovalSocket.setTimeout(SO_RCVTIMEO, on: connection.descriptor, seconds: 0)
        pushes.sync {
            connection.draw = draw
            push(to: connection)
        }
        // One request per connection: whatever else it sends ends it, as its closing does.
        _ = try? reader.next(ShareRequest.self)
        connection.end()
        pushes.sync { connection.draw = nil }
    }

    // MARK: - Pushes

    /// Push soon. Changes that come before the push runs are one push.
    private func queuePush() {
        let isFirst = lock.withLock { () -> Bool in
            defer { pushIsQueued = true }
            return !pushIsQueued
        }
        guard isFirst else { return }
        pushes.async { [weak self] in
            guard let self else { return }
            let open = lock.withLock { () -> [Connection] in
                pushIsQueued = false
                return Array(connections.values)
            }
            open.forEach(push)
        }
    }

    /// On `pushes`. A reader that does not read is ended, so that it holds up the others once at most.
    private func push(to connection: Connection) {
        guard let reply = connection.draw?() else { return }
        do { try connection.write(reply) } catch { connection.end() }
    }
}
