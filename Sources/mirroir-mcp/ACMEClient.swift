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
// ABOUTME: The ACME wire client (RFC 8555): directory, nonces, signed requests with badNonce retry, account, order,
// ABOUTME: authorization, challenge, finalize, polling, certificate download and renewal information (RFC 9773).

import CryptoKit
import Foundation

/// Speaks ACME to one directory with one account key. Used from one thread at a time.
final class ACMEClient: @unchecked Sendable {
    // @unchecked Sendable: `directory`, `nonce` and `accountURL` are guarded by `lock`.

    /// How often a request refused with badNonce is sent again with the fresh nonce (RFC 8555 section 6.5).
    static let badNonceRetries = 5
    /// Seconds between two polls when the authority names no Retry-After.
    static let defaultPollInterval: TimeInterval = 2
    /// The longest Retry-After honoured while polling.
    static let maxPollInterval: TimeInterval = 30
    /// The longest an authorization or an order is polled.
    static let pollTimeout: TimeInterval = 180

    let directoryURL: URL
    private let accountKey: any ACMEAccountKey
    private let transport: any ACMEHTTPTransporting
    private let sleep: @Sendable (TimeInterval) -> Void
    private let lock = NSLock()
    private var directory: ACMEMessages.Directory?
    private var nonce: String?
    private var accountURL: String?

    init(directoryURL: URL, accountKey: any ACMEAccountKey, transport: any ACMEHTTPTransporting,
         sleep: @escaping @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.directoryURL = directoryURL
        self.accountKey = accountKey
        self.transport = transport
        self.sleep = sleep
    }

    /// The account key's public half, which the key authorization names.
    var accountPublicKey: P256.Signing.PublicKey { accountKey.publicKey }

    /// Whether the directory has answered with this key's account: the key works there.
    var hasAccount: Bool { lock.withLock { accountURL != nil } }

    // MARK: - Directory, nonces, account

    /// The directory, fetched once.
    func loadDirectory() throws -> ACMEMessages.Directory {
        if let cached = lock.withLock({ directory }) { return cached }
        let response = try transport.send(url: directoryURL, body: nil)
        guard response.status == 200 else { throw failure(response, what: "the directory") }
        let loaded = try decode(ACMEMessages.Directory.self, response.body, what: "the directory")
        lock.withLock { directory = loaded }
        return loaded
    }

    /// Find or create the account of this key (RFC 8555 section 7.3). The
    /// terms of service are agreed only when `agreeToTerms` says the user did.
    ///
    /// - Returns: The account URL, which signs every later request.
    @discardableResult
    func account(agreeToTerms: Bool, contact: String?) throws -> String {
        if let known = lock.withLock({ accountURL }) { return known }
        let directory = try loadDirectory()
        if directory.meta?.externalAccountRequired == true { throw ACMEError.externalAccountRequired }
        let terms = directory.meta?.termsOfService
        guard agreeToTerms || terms == nil else { throw ACMEError.termsNotAgreed(terms) }
        let request = ACMEMessages.NewAccount(termsOfServiceAgreed: agreeToTerms,
                                              contact: contact.map { ["mailto:" + $0] }, onlyReturnExisting: nil)
        let response = try post(directory.newAccount, payload: try JSONEncoder().encode(request), signer: .jwk)
        guard response.status == 200 || response.status == 201, let location = response.header("Location") else {
            throw ACMEError.unexpected("newAccount answered HTTP \(response.status) without a Location")
        }
        lock.withLock { accountURL = location }
        return location
    }

    // MARK: - Order

    /// Create an order for `hostname`; `replaces` is the ARI certificate ID of the certificate it renews.
    ///
    /// - Returns: The order's URL and the order.
    func newOrder(hostname: String, replaces: String?) throws -> (url: String, order: ACMEMessages.Order) {
        let directory = try loadDirectory()
        let request = ACMEMessages.NewOrder(identifiers: [.dns(hostname)], replaces: replaces)
        let response = try post(directory.newOrder, payload: try JSONEncoder().encode(request))
        guard response.status == 201, let location = response.header("Location") else {
            throw ACMEError.unexpected("newOrder answered HTTP \(response.status) without a Location")
        }
        return (location, try decode(ACMEMessages.Order.self, response.body, what: "the order"))
    }

    func order(_ url: String) throws -> ACMEMessages.Order {
        try decode(ACMEMessages.Order.self, try postAsGet(url).body, what: "the order")
    }

    func authorization(_ url: String) throws -> ACMEMessages.Authorization {
        try decode(ACMEMessages.Authorization.self, try postAsGet(url).body, what: "the authorization")
    }

    /// Tell the authority the challenge is ready to be validated: an empty JSON object (RFC 8555 section 7.5.1).
    func respond(toChallenge url: String) throws {
        let response = try post(url, payload: Data("{}".utf8))
        guard response.status == 200 else { throw ACMEError.unexpected("the challenge answered HTTP \(response.status)") }
    }

    /// Poll the authorization until it is no longer pending.
    func awaitAuthorization(_ url: String) throws -> ACMEMessages.Authorization {
        try poll(what: "authorization") {
            let response = try postAsGet(url)
            let authorization = try decode(ACMEMessages.Authorization.self, response.body, what: "the authorization")
            return (authorization.status == "pending" ? nil : authorization, response)
        }
    }

    /// Poll the order until it leaves `pending` (before finalize) or `processing` (after).
    func awaitOrder(_ url: String, while states: Set<String>) throws -> ACMEMessages.Order {
        try poll(what: "order") {
            let response = try postAsGet(url)
            let order = try decode(ACMEMessages.Order.self, response.body, what: "the order")
            return (states.contains(order.status) ? nil : order, response)
        }
    }

    /// Finalize with `csr` (DER).
    func finalize(_ order: ACMEMessages.Order, csr: [UInt8]) throws -> ACMEMessages.Order {
        let request = ACMEMessages.Finalize(csr: ACMEJWS.base64url(csr))
        let response = try post(order.finalize, payload: try JSONEncoder().encode(request))
        guard response.status == 200 else { throw ACMEError.unexpected("finalize answered HTTP \(response.status)") }
        return try decode(ACMEMessages.Order.self, response.body, what: "the finalized order")
    }

    /// The certificate chain, PEM, leaf first (RFC 8555 section 7.4.2).
    func certificate(_ url: String) throws -> String {
        let response = try postAsGet(url)
        guard let chain = String(data: response.body, encoding: .utf8),
              chain.contains(TLSIdentityLoader.certificateBegin) else {
            throw ACMEError.unexpected("the certificate download is not a PEM chain")
        }
        return chain
    }

    /// The renewal window the authority suggests for `certificateID`, or nil when it offers no ARI.
    func renewalInfo(certificateID: String) throws -> ACMEMessages.RenewalInfo? {
        guard let base = try loadDirectory().renewalInfo, let url = URL(string: base + "/" + certificateID) else {
            return nil
        }
        let response = try transport.send(url: url, body: nil)
        storeNonce(of: response)
        guard response.status == 200 else { throw failure(response, what: "the renewal information") }
        return try decode(ACMEMessages.RenewalInfo.self, response.body, what: "the renewal information")
    }

    // MARK: - Signed requests

    private func postAsGet(_ url: String) throws -> ACMEHTTPResponse {
        let response = try post(url, payload: Data())
        guard response.status == 200 else { throw ACMEError.unexpected("\(url) answered HTTP \(response.status)") }
        return response
    }

    /// A signed POST, sent again with the fresh nonce when the authority refuses the old one.
    private func post(_ url: String, payload: Data, signer: ACMEJWS.Signer? = nil) throws -> ACMEHTTPResponse {
        guard let target = URL(string: url) else { throw ACMEError.unexpected("a resource URL does not parse") }
        var attempt = 0
        while true {
            let identity: ACMEJWS.Signer
            if let signer {
                identity = signer
            } else if let account = lock.withLock({ accountURL }) {
                identity = .kid(account)
            } else {
                throw ACMEError.unexpected("a request was signed before the account was known")
            }
            let body = try ACMEJWS.body(payload: payload, url: url, nonce: try freshNonce(), signer: identity,
                                        key: accountKey)
            let response = try transport.send(url: target, body: body)
            storeNonce(of: response)
            guard response.status >= 400 else { return response }
            let error = failure(response, what: url)
            if case .problem(let problem, _) = error, problem.shortType == "badNonce", attempt < Self.badNonceRetries {
                attempt += 1
                continue
            }
            throw error
        }
    }

    /// The nonce of the last answer, or a new one from newNonce. Each nonce is used once.
    private func freshNonce() throws -> String {
        if let stored = lock.withLock({ () -> String? in
            defer { nonce = nil }
            return nonce
        }) { return stored }
        guard let url = URL(string: try loadDirectory().newNonce) else {
            throw ACMEError.unexpected("the newNonce URL does not parse")
        }
        let response = try transport.send(url: url, body: nil)
        guard let fresh = response.header("Replay-Nonce") else {
            throw ACMEError.unexpected("newNonce answered HTTP \(response.status) without a Replay-Nonce")
        }
        return fresh
    }

    private func storeNonce(of response: ACMEHTTPResponse) {
        guard let fresh = response.header("Replay-Nonce") else { return }
        lock.withLock { nonce = fresh }
    }

    /// Call `step` until it returns a value, waiting the Retry-After the authority asks, up to `pollTimeout`.
    private func poll<T>(what: String, _ step: () throws -> (T?, ACMEHTTPResponse)) throws -> T {
        var waited: TimeInterval = 0
        while true {
            let (value, response) = try step()
            if let value { return value }
            let delay = Self.retryAfter(response.header("Retry-After"))
            guard waited + delay <= Self.pollTimeout else { throw ACMEError.timedOut(what) }
            sleep(delay)
            waited += delay
        }
    }

    /// Seconds of a Retry-After in delta-seconds form, within the poll bounds.
    static func retryAfter(_ value: String?) -> TimeInterval {
        guard let value, let seconds = TimeInterval(value.trimmingCharacters(in: .whitespaces)), seconds >= 0 else {
            return defaultPollInterval
        }
        return min(max(seconds, 1), maxPollInterval)
    }

    private func failure(_ response: ACMEHTTPResponse, what: String) -> ACMEError {
        if let problem = try? JSONDecoder().decode(ACMEMessages.Problem.self, from: response.body),
           problem.type != nil || problem.detail != nil {
            return .problem(problem, status: response.status)
        }
        return .unexpected("\(what) answered HTTP \(response.status)")
    }

    private func decode<T: Decodable>(_ type: T.Type, _ body: Data, what: String) throws -> T {
        do {
            return try ACMEMessages.decoder().decode(type, from: body)
        } catch {
            throw ACMEError.unexpected("\(what) is not the JSON ACME defines")
        }
    }
}
