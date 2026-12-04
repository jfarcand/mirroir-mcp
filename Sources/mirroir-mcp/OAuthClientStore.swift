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
// ABOUTME: The clients the local OAuth server knows: built in, owner-made, self-registered or described by a metadata document.
// ABOUTME: Persisted in clients.json under the state flock; self-registered ones expire unless used, pending ones capped per address.

import Foundation
import HelperLib

/// Session accumulator for registered clients. All state is under `lock`.
/// The server and `mirroir-mcp auth client` both write `clients.json`, so a
/// change is always lock, re-read, apply, replace, and a lookup re-reads the
/// file when its stamp moved (at most once per `reloadInterval`). A client
/// the owner removed is unknown to the server from then on, and so are the
/// tokens it was issued (`LocalAuthorizationServer.verify`).
///
/// Self-registered clients carry an expiry: one nobody authorized is gone
/// after `Lifetimes.pending`, an authorized one after `Lifetimes.inactivity`
/// without a code exchange or refresh. Gone clients are unknown to lookups
/// at once and leave the file at its next write. Built-in clients live in
/// memory only and cannot be added, replaced or removed.
final class OAuthClientStore: @unchecked Sendable {

    /// How long self-registered clients are kept.
    struct Lifetimes: Sendable {
        /// A client no owner has authorized yet.
        let pending: TimeInterval
        /// An authorized client, from its last use.
        let inactivity: TimeInterval

        static let standard = Lifetimes(
            pending: TimeInterval(TimingConstants.oauthPendingRegistrationLifetimeSeconds),
            inactivity: TimeInterval(TimingConstants.oauthClientInactivityLifetimeSeconds))
    }

    /// How many self-registered clients may wait for an owner at once.
    struct PendingQuota: Sendable {
        /// For one registrant address group; past it the group's oldest
        /// waiting client is forgotten.
        let perGroup: Int
        /// Across every group, to bound memory; never met by forgetting
        /// another group's client.
        let total: Int

        static let standard = PendingQuota(
            perGroup: TimingConstants.oauthMaxPendingRegistrationsPerAddress,
            total: TimingConstants.oauthMaxPendingRegistrationsTotal)
    }

    /// The persisted form of `clients.json`.
    private struct ClientsFile: Codable {
        var clients: [OAuthClient]
    }

    /// Why a client could not be added or changed.
    enum ChangeError: LocalizedError, Equatable {
        case duplicateID(String)
        /// The id belongs to a client a metadata document may not rewrite.
        case notAMetadataDocument(String)
        /// Other address groups fill the pending quota's total; the oldest
        /// of their waiting clients expires in `retryAfter` whole seconds.
        case pendingRegistrationsFull(retryAfter: Int)

        var errorDescription: String? {
            switch self {
            case .duplicateID(let id): return "A client with id \(id) already exists."
            case .notAMetadataDocument(let id): return "The client \(id) is not described by a metadata document."
            case .pendingRegistrationsFull(let retryAfter):
                return "Too many registrations wait for an owner; one expires in \(retryAfter) seconds."
            }
        }
    }

    private let directory: String
    private let path: String
    private let builtIn: [String: OAuthClient]
    private let lifetimes: Lifetimes
    private let reloadInterval: TimeInterval
    private let now: @Sendable () -> Date

    private let lock = NSLock()
    private var clients: [String: OAuthClient] = [:]
    private var stamp: OAuthStateFile.Stamp?
    /// When the file was last looked at, on `uptime`: a clock set back or
    /// forward must not stretch or skip the reload interval.
    private var lastLook = -TimeInterval.infinity
    private let uptime: @Sendable () -> TimeInterval

    /// Load the clients in `directory`.
    ///
    /// - Parameter builtIn: Clients that are part of the server; looked up
    ///   before the stored ones, never written.
    /// - Throws: `OAuthStateFile` and `PrivateFile` errors for a file that
    ///   cannot be trusted or read.
    init(directory: String, builtIn: [OAuthClient] = [], lifetimes: Lifetimes = .standard,
         reloadInterval: TimeInterval = TimeInterval(TimingConstants.oauthStateReloadIntervalSeconds),
         now: @escaping @Sendable () -> Date = { Date() },
         uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        self.directory = directory
        self.path = directory + "/" + OAuthStateFile.clientsFileName
        self.builtIn = Dictionary(builtIn.map { ($0.clientID, $0) }, uniquingKeysWith: { first, _ in first })
        self.lifetimes = lifetimes
        self.reloadInterval = reloadInterval
        self.now = now
        self.uptime = uptime
        try lock.withLock { try readClients() }
    }

    /// The client `id`, or nil when none is registered or it expired.
    func client(id: String) -> OAuthClient? {
        if let client = builtIn[id] { return client }
        return lock.withLock {
            reloadIfChanged(force: false)
            return clients[id].flatMap { isLive($0, at: now()) ? $0 : nil }
        }
    }

    /// Every stored client that has not expired, oldest first.
    func all() -> [OAuthClient] {
        lock.withLock {
            reloadIfChanged(force: true)
            let current = now()
            return clients.values.filter { isLive($0, at: current) }
                .sorted { ($0.createdAt, $0.clientID) < ($1.createdAt, $1.clientID) }
        }
    }

    /// Register `client`. With `pendingQuota`, self-registered clients
    /// waiting for an owner are counted per registrant address group
    /// (`OAuthClient.registrantGroup`): a group past its share forgets its
    /// own oldest waiting client to make room, never another group's, so a
    /// flood from other addresses cannot push out a registration the owner
    /// is about to approve.
    ///
    /// - Throws: `ChangeError.pendingRegistrationsFull` when other groups
    ///   alone fill the total, `ChangeError.duplicateID`, or a state-file error.
    func add(_ client: OAuthClient, pendingQuota: PendingQuota? = nil) throws {
        guard builtIn[client.clientID] == nil else { throw ChangeError.duplicateID(client.clientID) }
        try lock.withLock {
            try change { clients in
                guard clients[client.clientID] == nil else { throw ChangeError.duplicateID(client.clientID) }
                if let pendingQuota { try makeRoom(for: client, quota: pendingQuota, in: &clients) }
                clients[client.clientID] = client
            }
        }
    }

    /// Store `client`, read from its metadata document, in place of the row
    /// its id names, if any. A row that is not a metadata document's is
    /// never rewritten by a URL's content. The first authorization is kept.
    ///
    /// - Throws: `ChangeError.notAMetadataDocument`, or a state-file error.
    func storeMetadataDocument(_ client: OAuthClient) throws {
        guard builtIn[client.clientID] == nil, client.registration == .metadataDocument else {
            throw ChangeError.notAMetadataDocument(client.clientID)
        }
        try lock.withLock {
            try change { clients in
                var stored = client
                if let existing = clients[client.clientID] {
                    guard existing.registration == .metadataDocument else {
                        throw ChangeError.notAMetadataDocument(client.clientID)
                    }
                    stored.authorizedAt = existing.authorizedAt ?? client.authorizedAt
                }
                clients[client.clientID] = stored
            }
        }
    }

    /// Note that the owner authorized `id` on the consent page, or that the
    /// authorization was used (a code exchange or a refresh): it is no longer
    /// pending, and an expiring client's inactivity period starts again.
    ///
    /// - Throws: a state-file error.
    func recordUse(id: String) throws {
        guard builtIn[id] == nil else { return }
        try lock.withLock {
            try change { clients in
                guard var client = clients[id] else { return }
                let current = now()
                if client.authorizedAt == nil { client.authorizedAt = current }
                if client.expiresAt != nil { client.expiresAt = current + lifetimes.inactivity }
                clients[id] = client
            }
        }
    }

    /// Remove the client `id`. Returns false when there was none.
    ///
    /// - Throws: a state-file error.
    @discardableResult
    func remove(id: String) throws -> Bool {
        guard builtIn[id] == nil else { return false }
        return try lock.withLock {
            var removed = false
            try change { clients in
                removed = clients.removeValue(forKey: id) != nil
            }
            return removed
        }
    }

    /// How long a self-registered client lives without being used.
    var inactivityLifetime: TimeInterval { lifetimes.inactivity }

    /// The store's clock.
    var currentDate: Date { now() }

    // MARK: - Under the lock

    /// Whether `client` is still known at `current`.
    private func isLive(_ client: OAuthClient, at current: Date) -> Bool {
        if let expiresAt = client.expiresAt, expiresAt <= current { return false }
        if client.isPending, client.createdAt + lifetimes.pending <= current { return false }
        return true
    }

    /// Forget the oldest waiting clients of `client`'s own group until it
    /// fits `quota`. Clients past the pending lifetime are already gone
    /// (`change` drops them), so every other group's waiting client counted
    /// here is younger than that lifetime and is kept.
    private func makeRoom(for client: OAuthClient, quota: PendingQuota,
                          in clients: inout [String: OAuthClient]) throws {
        let waiting = clients.values.filter(\.isPending)
            .sorted { ($0.createdAt, $0.clientID) < ($1.createdAt, $1.clientID) }
        var own = waiting.filter { $0.registrantGroup == client.registrantGroup }
        let others = waiting.filter { $0.registrantGroup != client.registrantGroup }
        var forgotten = 0
        while !own.isEmpty, own.count >= quota.perGroup || others.count + own.count >= quota.total {
            clients[own.removeFirst().clientID] = nil
            forgotten += 1
        }
        if forgotten > 0 {
            DebugLog.log("oauth", "forgot \(forgotten) registration(s) of one address nobody authorized, to make room")
        }
        guard others.count + own.count < quota.total else {
            let frees = others.first.map { $0.createdAt + lifetimes.pending } ?? now()
            let retryAfter = max(1, Int(frees.timeIntervalSince(now()).rounded(.up)))
            DebugLog.log("oauth", "refused a registration: other addresses fill the pending registrations")
            throw ChangeError.pendingRegistrationsFull(retryAfter: retryAfter)
        }
    }

    /// Apply `body` to the clients on disk: lock, re-read, drop the gone,
    /// apply, replace.
    private func change(_ body: (inout [String: OAuthClient]) throws -> Void) throws {
        try OAuthStateFile.withExclusiveLock(in: directory) {
            try readClients()
            let current = now()
            var next = clients.filter { isLive($0.value, at: current) }
            try body(&next)
            try OAuthStateFile.write(
                ClientsFile(clients: next.values.sorted { $0.clientID < $1.clientID }), to: path)
            clients = next
            stamp = OAuthStateFile.stamp(of: path)
            lastLook = uptime()
        }
    }

    private func reloadIfChanged(force: Bool) {
        let looked = uptime()
        guard force || looked - lastLook >= reloadInterval else { return }
        lastLook = looked
        guard OAuthStateFile.stamp(of: path) != stamp else { return }
        do {
            try readClients()
        } catch {
            DebugLog.persist("oauth", "clients.json could not be re-read; keeping the clients in memory: \(error)")
        }
    }

    private func readClients() throws {
        let file = try OAuthStateFile.read(ClientsFile.self, from: path)
        clients = Dictionary(file?.clients.map { ($0.clientID, $0) } ?? [], uniquingKeysWith: { _, last in last })
        stamp = OAuthStateFile.stamp(of: path)
    }
}
