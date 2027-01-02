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
// ABOUTME: Codes, access tokens and grants of the local OAuth server: minted, exchanged, rotated, verified and revoked here.
// ABOUTME: Codes and access tokens live in memory; grants and refresh families persist in grants.json, shared with the CLI.

import Foundation
import HelperLib

/// Session accumulator for everything a client is issued. All state is under
/// `lock`; `grants.json` is re-read under the state flock before every
/// change, and checked for the other process's changes before a verify.
///
/// Rules it enforces:
/// - A code works once, for its client and redirect URI, before it expires;
///   PKCE is checked after the code is spent, so a wrong verifier spends it.
///   A code presented again revokes the grant it created.
/// - A refresh token works once. Its hash is retired; presenting a retired
///   one revokes the whole grant. No refresh outlives the grant's family cap.
/// - An access token is valid only for the one resource it was issued for.
/// - With a `bound`, nothing is issued, refreshed or accepted for a grant the
///   bound does not know, nor past the end it gives.
final class OAuthGrantStore: @unchecked Sendable {

    /// An access token's record. Memory only: after a restart clients refresh.
    private struct AccessRecord {
        let summary: AccessGrantSummary
        /// Whether the token hangs off a persisted grant, which must still exist.
        let persisted: Bool
    }

    private let directory: String
    private let path: String
    private let lifetimes: Lifetimes
    private let bound: (any GrantBounding)?
    private let now: @Sendable () -> Date
    private let reloadInterval: TimeInterval

    private let lock = NSLock()
    private var grants: [String: OAuthGrant] = [:]
    private var stamp: OAuthStateFile.Stamp?
    /// When the file was last looked at, on `uptime`: a clock set back or
    /// forward must not stretch or skip the reload interval.
    private var lastLook = -TimeInterval.infinity
    private let uptime: @Sendable () -> TimeInterval
    private var codes: [String: AuthorizationCodeRecord] = [:]
    /// Codes already exchanged, with their client: only that client's replay revokes the grant.
    private var spentCodes: [String: (grantID: String, clientID: String, expiresAt: Date)] = [:]
    private var accessTokens: [String: AccessRecord] = [:]
    private var revokeHooks: [@Sendable (String) -> Void] = []
    /// Grants the other process removed, found while re-reading the file for
    /// a change of this one; the next `fire` reports them.
    private var removedElsewhere: [String] = []

    /// Load the grants in `directory`.
    ///
    /// - Parameters:
    ///   - fileName: The file in `directory` that holds them.
    ///   - bound: What limits the grants of this store; nil for the owner's applications.
    /// - Throws: `OAuthStateFile` and `PrivateFile` errors for a file that
    ///   cannot be trusted or read.
    init(directory: String, fileName: String = OAuthStateFile.grantsFileName, bound: (any GrantBounding)? = nil,
         lifetimes: Lifetimes = .standard,
         reloadInterval: TimeInterval = TimeInterval(TimingConstants.oauthStateReloadIntervalSeconds),
         now: @escaping @Sendable () -> Date = { Date() },
         uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        self.directory = directory
        self.path = directory + "/" + fileName
        self.bound = bound
        self.lifetimes = lifetimes
        self.reloadInterval = reloadInterval
        self.now = now
        self.uptime = uptime
        try lock.withLock { try readGrants() }
    }

    // MARK: - Codes

    /// Mint a code for an approved authorization request; its exchange makes the grant `grantID`.
    func issueCode(clientID: String, redirectURI: String, codeChallenge: String, scope: Set<String>,
                   resource: ResourceIdentifier, grantID: String = OAuthGrantStore.newGrantID()) -> String {
        let code = OAuthSecret.generate(.authorizationCode)
        lock.withLock {
            let current = now()
            codes = codes.filter { $0.value.expiresAt > current }
            spentCodes = spentCodes.filter { $0.value.expiresAt > current }
            codes[OAuthSecret.hash(code)] = AuthorizationCodeRecord(
                clientID: clientID, redirectURI: redirectURI, codeChallenge: codeChallenge, scope: scope,
                resource: resource, grantID: grantID,
                expiresAt: current + lifetimes.code)
        }
        return code
    }

    /// Exchange `code` for a new grant's tokens (`authorization_code`).
    func redeem(code: String, clientID: String, redirectURI: String, verifier: String,
                resource: ResourceIdentifier?) -> Result<TokenIssue, OAuthError> {
        let hash = OAuthSecret.hash(code)
        var revoked: [String] = []
        let result: Result<TokenIssue, OAuthError> = lock.withLock {
            // A spent code revokes its grant only when its own client presents it
            // again; any other client is told what an unknown code is told.
            if let spent = spentCodes[hash], spent.clientID == clientID {
                revoked = removeGrants { $0.grantID == spent.grantID }
                return .failure(OAuthError(.invalidGrant, "The authorization code was already used."))
            }
            guard let record = codes[hash], record.clientID == clientID, record.redirectURI == redirectURI else {
                return .failure(OAuthError(.invalidGrant, "Unknown authorization code for this client."))
            }
            codes[hash] = nil
            spentCodes[hash] = (record.grantID, record.clientID, record.expiresAt)
            let current = now()
            guard record.expiresAt > current else {
                return .failure(OAuthError(.invalidGrant, "The authorization code expired."))
            }
            guard PKCE.verify(verifier: verifier, challenge: record.codeChallenge) else {
                return .failure(OAuthError(.invalidGrant, "The code_verifier does not match the code_challenge."))
            }
            if let resource, resource != record.resource {
                return .failure(OAuthError(.invalidTarget, "The resource is not the one authorized."))
            }
            guard let end = end(ofGrant: record.grantID, at: current) else {
                return .failure(OAuthError(.invalidGrant, "The access this code was for has ended."))
            }
            let refresh = OAuthSecret.generate(.refreshToken)
            let grant = OAuthGrant(
                grantID: record.grantID, clientID: clientID, scope: record.scope.sorted(),
                resource: record.resource.canonical, createdAt: current,
                familyExpiresAt: current + lifetimes.family, refreshHash: OAuthSecret.hash(refresh),
                refreshExpiresAt: current + min(lifetimes.refreshToken, lifetimes.family),
                retiredRefreshHashes: [], lastUsedAt: current)
            do {
                try change { grants in
                    grants[grant.grantID] = grant
                    dropOlder(than: grant, in: &grants)
                }
            } catch {
                return .failure(OAuthError(.serverError, "The grant could not be saved."))
            }
            return .success(mintAccess(grantID: grant.grantID, clientID: clientID, scope: record.scope,
                                       resource: record.resource, persisted: true, refreshToken: refresh,
                                       until: end))
        }
        fire(revoked)
        return result
    }

    // MARK: - Refresh

    /// The used refresh tokens a grant remembers, newest last. Presenting one of
    /// them revokes the grant; an older one is refused as unknown. Bounded, so a
    /// client that refreshes for months does not grow the state file and slow
    /// every token check.
    static let retiredRefreshWindow = 32

    /// Rotate `token` (`refresh_token`). `scope` may narrow the grant's;
    /// `resource`, when sent, must be the grant's.
    func refresh(token: String, clientID: String, scope: Set<String>?,
                 resource: ResourceIdentifier?) -> Result<TokenIssue, OAuthError> {
        let hash = OAuthSecret.hash(token)
        var revoked: [String] = []
        let result: Result<TokenIssue, OAuthError> = lock.withLock {
            let outcome: Result<TokenIssue, OAuthError>
            do {
                outcome = try changeReturning { grants -> Result<TokenIssue, OAuthError> in
                    let current = now()
                    // A used token revokes its grant only when the grant's own client
                    // presents it; any other client is told what an unknown token is told.
                    if let stolen = grants.values.first(where: { $0.retiredRefreshHashes.contains(hash) }),
                       stolen.clientID == clientID {
                        grants[stolen.grantID] = nil
                        revoked.append(stolen.grantID)
                        return .failure(OAuthError(.invalidGrant, "The refresh token was already used."))
                    }
                    guard var grant = grants.values.first(where: { $0.refreshHash == hash }),
                          grant.clientID == clientID,
                          grant.refreshExpiresAt > current, grant.familyExpiresAt > current,
                          let end = end(ofGrant: grant.grantID, at: current),
                          let bound = ResourceIdentifier(grant.resource) else {
                        return .failure(OAuthError(.invalidGrant, "Unknown or expired refresh token."))
                    }
                    let granted = Set(grant.scope)
                    if let scope, !scope.isSubset(of: granted) {
                        return .failure(OAuthError(.invalidScope, "The scope exceeds the grant's."))
                    }
                    if let resource, resource != bound {
                        return .failure(OAuthError(.invalidTarget, "The resource is not the grant's."))
                    }
                    let next = OAuthSecret.generate(.refreshToken)
                    grant.retiredRefreshHashes.append(hash)
                    grant.retiredRefreshHashes = Array(grant.retiredRefreshHashes.suffix(Self.retiredRefreshWindow))
                    grant.refreshHash = OAuthSecret.hash(next)
                    grant.refreshExpiresAt = min(current + lifetimes.refreshToken, grant.familyExpiresAt)
                    grant.lastUsedAt = current
                    grants[grant.grantID] = grant
                    return .success(mintAccess(grantID: grant.grantID, clientID: clientID, scope: scope ?? granted,
                                               resource: bound, persisted: true, refreshToken: next, until: end))
                }
            } catch {
                outcome = .failure(OAuthError(.serverError, "The grant could not be saved."))
            }
            dropAccess(for: revoked)
            return outcome
        }
        fire(revoked)
        return result
    }

    // MARK: - Client credentials

    /// An access token for an owner-made machine client (`client_credentials`).
    /// No grant is persisted and no refresh token issued.
    func issueClientToken(clientID: String, scope: Set<String>, resource: ResourceIdentifier) -> TokenIssue {
        lock.withLock {
            mintAccess(grantID: Self.clientGrantPrefix + clientID, clientID: clientID, scope: scope,
                       resource: resource, persisted: false, refreshToken: nil)
        }
    }

    // MARK: - Verification

    /// Whether `bearer` is a live access token issued for `resource`.
    func verify(bearer: String, for resource: ResourceIdentifier) -> TokenVerdict {
        var revoked: [String] = []
        let verdict: TokenVerdict = lock.withLock {
            revoked = reloadIfChanged()
            let hash = OAuthSecret.hash(bearer)
            guard let record = accessTokens[hash] else { return .invalid }
            guard record.summary.expiresAt > now() else {
                accessTokens[hash] = nil
                return .invalid
            }
            guard record.summary.resource == resource,
                  !record.persisted || grants[record.summary.grantID] != nil,
                  end(ofGrant: record.summary.grantID, at: now()) != nil else { return .invalid }
            return .valid(record.summary)
        }
        fire(revoked)
        return verdict
    }

    // MARK: - Revocation

    /// Revoke what `token` belongs to, for `clientID` (RFC 7009). An access or
    /// refresh token of a grant withdraws the whole grant; a
    /// `client_credentials` access token only itself.
    func revoke(token: String, clientID: String) -> Revocation {
        let hash = OAuthSecret.hash(token)
        var revoked: [String] = []
        let outcome: Revocation = lock.withLock {
            revoked = reloadIfChanged(force: true)
            if let record = accessTokens[hash] {
                guard record.summary.clientID == clientID else { return .otherClient }
                guard record.persisted else {
                    accessTokens[hash] = nil
                    return .revoked
                }
                revoked += removeGrants { $0.grantID == record.summary.grantID }
                return .revoked
            }
            guard let grant = grants.values.first(where: {
                $0.refreshHash == hash || $0.retiredRefreshHashes.contains(hash)
            }) else { return .unknown }
            guard grant.clientID == clientID else { return .otherClient }
            revoked += removeGrants { $0.grantID == grant.grantID }
            return .revoked
        }
        fire(revoked)
        return outcome
    }

    // MARK: - The owner's view

    /// Every grant still alive, oldest first.
    func all() -> [OAuthGrant] {
        var revoked: [String] = []
        let live: [OAuthGrant] = lock.withLock {
            revoked = reloadIfChanged(force: true)
            let current = now()
            return grants.values.filter { $0.familyExpiresAt > current && $0.refreshExpiresAt > current }
                .sorted { ($0.createdAt, $0.grantID) < ($1.createdAt, $1.grantID) }
        }
        fire(revoked)
        return live
    }

    /// Withdraw the grant `grantID`, or every grant when it is nil, with
    /// their tokens. Returns the ids withdrawn.
    ///
    /// - Throws: a state-file error; nothing is withdrawn then.
    @discardableResult
    func revoke(grantID: String?) throws -> [String] {
        var revoked: [String] = []
        try lock.withLock {
            try change { grants in
                revoked = grants.keys.filter { grantID == nil || $0 == grantID }.sorted()
                revoked.forEach { grants[$0] = nil }
            }
            dropAccess(for: revoked)
        }
        fire(revoked)
        return revoked
    }

    /// Withdraw the grants whose id `matches`, with their tokens, from memory
    /// even when the file cannot be written. Returns the ids withdrawn.
    @discardableResult
    func withdraw(where matches: (String) -> Bool) -> [String] {
        let revoked = lock.withLock { removeGrants { matches($0.grantID) } }
        fire(revoked)
        return revoked
    }

    /// Re-read `grants.json` if the other process changed it, and tell the
    /// hooks about the grants it removed.
    func noticeExternalChanges() {
        let revoked = lock.withLock { reloadIfChanged() }
        fire(revoked)
    }

    /// The client of the grant `grantID`, or nil once it is withdrawn, by this process or the other. The
    /// hooks hear of the other's at the next request or timer, not from here: this is asked mid-call.
    func clientID(ofGrant grantID: String) -> String? {
        lock.withLock {
            removedElsewhere += reloadIfChanged()
            return grants[grantID]?.clientID
        }
    }

    /// Run `hook` with the grant id of every grant withdrawn, by revocation,
    /// replay, or the other process.
    func onRevoke(_ hook: @escaping @Sendable (String) -> Void) {
        lock.withLock { revokeHooks.append(hook) }
    }

    // MARK: - Under the lock

    /// When the grant `grantID` ends at the latest: never for a store without a bound, nil when it is not good.
    private func end(ofGrant grantID: String, at current: Date) -> Date? {
        guard let bound else { return .distantFuture }
        guard let end = bound.end(ofGrant: grantID), end > current else { return nil }
        return end
    }

    /// Under a bound, keep only the newest grants of the party `grant` belongs
    /// to, so a guest who signs in again and again does not grow the file.
    /// Nobody is told: the party still has access, with its newer grants.
    private func dropOlder(than grant: OAuthGrant, in grants: inout [String: OAuthGrant]) {
        guard let bound else { return }
        let older = grants.values.filter { $0.grantID != grant.grantID && bound.sameParty($0.grantID, grant.grantID) }
            .sorted { ($0.createdAt, $0.grantID) < ($1.createdAt, $1.grantID) }
        let dropped = older.dropLast(TimingConstants.sharingGrantsPerGuest - 1).map(\.grantID)
        dropped.forEach { grants[$0] = nil }
        dropAccess(for: dropped)
    }

    /// Mint an access token that lasts its usual time, and never past `until`.
    /// Expired ones are dropped first, so the map holds only live tokens
    /// however many are minted.
    private func mintAccess(grantID: String, clientID: String, scope: Set<String>, resource: ResourceIdentifier,
                            persisted: Bool, refreshToken: String?, until: Date = .distantFuture) -> TokenIssue {
        let current = now()
        let expiresAt = min(current + lifetimes.accessToken, until)
        accessTokens = accessTokens.filter { $0.value.summary.expiresAt > current }
        let token = OAuthSecret.generate(.accessToken)
        let summary = AccessGrantSummary(grantID: grantID, clientID: clientID, scope: scope, resource: resource,
                                         expiresAt: expiresAt)
        accessTokens[OAuthSecret.hash(token)] = AccessRecord(summary: summary, persisted: persisted)
        return TokenIssue(accessToken: token, expiresIn: Int(expiresAt.timeIntervalSince(current)), refreshToken: refreshToken,
                          scope: scope)
    }

    /// Remove the grants `matching` selects, with their access tokens, and
    /// persist. Returns their ids.
    private func removeGrants(matching: (OAuthGrant) -> Bool) -> [String] {
        var removed: [String] = []
        do {
            try change { grants in
                removed = grants.values.filter(matching).map(\.grantID)
                removed.forEach { grants[$0] = nil }
            }
        } catch {
            // The file could not be written: the grants still go from memory,
            // so this process refuses them, and the failure is logged. The
            // change may have taken some out before the write failed.
            let left = grants.values.filter(matching).map(\.grantID)
            left.forEach { grants[$0] = nil }
            removed += left
            DebugLog.persist("oauth", "revoking \(removed.count) grant(s) could not be saved: \(error)")
        }
        dropAccess(for: removed)
        return removed
    }

    /// Drop the access tokens of `grantIDs`.
    private func dropAccess(for grantIDs: [String]) {
        guard !grantIDs.isEmpty else { return }
        let gone = Set(grantIDs)
        accessTokens = accessTokens.filter { !gone.contains($0.value.summary.grantID) }
    }

    /// Apply `body` to the grants on disk: lock, re-read, apply, drop expired, replace.
    private func change(_ body: (inout [String: OAuthGrant]) -> Void) throws {
        try changeReturning { grants -> Void in body(&grants) }
    }

    private func changeReturning<Value>(_ body: (inout [String: OAuthGrant]) -> Value) throws -> Value {
        try OAuthStateFile.withExclusiveLock(in: directory) {
            let before = Set(grants.keys)
            try readGrants()
            let vanished = Array(before.subtracting(grants.keys))
            dropAccess(for: vanished)
            removedElsewhere += vanished
            let value = body(&grants)
            let current = now()
            grants = grants.filter { $0.value.familyExpiresAt > current && $0.value.refreshExpiresAt > current }
            try OAuthStateFile.write(GrantsFile(grants: grants.values.sorted { $0.grantID < $1.grantID }), to: path)
            stamp = OAuthStateFile.stamp(of: path)
            lastLook = uptime()
            return value
        }
    }

    /// Re-read `grants.json` when the other process changed it, at most once
    /// per `reloadInterval` unless `force`. Returns the ids of grants that
    /// disappeared; their access tokens are dropped.
    private func reloadIfChanged(force: Bool = false) -> [String] {
        let looked = uptime()
        guard force || looked - lastLook >= reloadInterval else { return [] }
        lastLook = looked
        guard OAuthStateFile.stamp(of: path) != stamp else { return [] }
        let before = Set(grants.keys)
        do {
            try readGrants()
        } catch {
            // Fail closed: a revocation written by the other process must not be
            // outlived by the copy in memory. The next readable file restores them.
            DebugLog.persist("oauth", "grants.json could not be re-read; every grant is withdrawn until it can be: \(error)")
            let gone = Array(grants.keys)
            grants = [:]
            // Forgotten, so the file is read again once it is readable, even if
            // it comes back with the same inode, time and size.
            stamp = nil
            dropAccess(for: gone)
            return gone
        }
        let gone = Array(before.subtracting(grants.keys))
        dropAccess(for: gone)
        return gone
    }

    /// Replace the grants in memory with the file's; none when it is missing.
    private func readGrants() throws {
        // Taken first: a file replaced while it is read is then read again.
        let found = OAuthStateFile.stamp(of: path)
        let file = try OAuthStateFile.read(GrantsFile.self, from: path)
        grants = Dictionary(file?.grants.map { ($0.grantID, $0) } ?? [], uniquingKeysWith: { _, last in last })
        stamp = found
    }

    /// Tell the hooks about `grantIDs`, and about the grants the other
    /// process removed that a change found, outside the lock.
    private func fire(_ grantIDs: [String]) {
        let (hooks, elsewhere): ([@Sendable (String) -> Void], [String]) = lock.withLock {
            defer { removedElsewhere = [] }
            return (revokeHooks, removedElsewhere)
        }
        let all = grantIDs + elsewhere.filter { !grantIDs.contains($0) }
        guard !all.isEmpty else { return }
        for id in all {
            hooks.forEach { $0(id) }
        }
    }
}
