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
// ABOUTME: Reads what a relay answers a pairing request: the grant that starts a pairing, the approval that ends it, and error codes.
// ABOUTME: Pure. The status is read before any body, and an error code is a member of a closed set, never the relay's text.

import Foundation

/// The `error` member of an answer (RFC 6749 section 5.2, RFC 8628 section 3.5), as a closed set.
enum RelayPairingErrorCode: String, Equatable, Sendable, CaseIterable {
    case rateLimited = "rate_limited"
    case temporarilyUnavailable = "temporarily_unavailable"
    case authorizationPending = "authorization_pending"
    case slowDown = "slow_down"
    case accessDenied = "access_denied"
    case expiredToken = "expired_token"
    case invalidGrant = "invalid_grant"
    case invalidRequest = "invalid_request"
    case invalidClient = "invalid_client"
    case unsupportedGrantType = "unsupported_grant_type"
    /// A code this Mac does not know.
    case other
    /// No code could be read: no body, no JSON object, no `error` text.
    case none

    /// The code as a log or a message names it: one of the known codes, `other` or `none`.
    var logName: String { rawValue }

    /// Whether the code is one a message may show.
    var isKnown: Bool { self != .other && self != .none }
}

/// What a relay answers the request that starts a pairing (RFC 8628 section 3.2).
struct RelayPairingGrant: Equatable, Sendable {
    let deviceCode: RelaySecret
    /// Shown as received: `RelayPairingResponse.isUserCode` held for it.
    let userCode: String
    let verificationURI: String
    /// Seconds both codes live: 1 to `RelayPairingWait.retryAfterCap`.
    let lifetime: Int
    /// Seconds between polls: `RelayPairingWait.firstInterval` to `RelayPairingWait.maxInterval`.
    let interval: Int
}

/// What a relay answers the poll that finds the pairing approved. It names no host: an
/// approval for another host than the one dialled is never made.
struct RelayPairingApproval: Equatable, Sendable {
    let enrolmentToken: RelaySecret
    /// Seconds the token lives: 1 to `RelayPairingWait.retryAfterCap`.
    let tokenLifetime: Int
    /// The sign-in provider and the account name, as the relay supplies them.
    let accountProvider: String
    let accountName: String
}

enum RelayPairingResponse {

    /// What a status means for a pairing, whatever the body holds.
    enum Kind: Equatable, Sendable {
        case success
        /// 429 or 503: wait, then go on.
        case refused
        /// Any other status: only its body's code can keep a pairing going.
        case stopped
    }

    static let ok = 200
    static let badRequest = 400
    static let notFound = 404
    static let tooManyRequests = 429
    static let serviceUnavailable = 503
    static let maxDeviceCode = 255
    /// A user code as a relay shows it (RFC 8628 section 6.1): this many groups of this many letters.
    static let userCodeGroups = 2
    static let userCodeGroupLength = 4
    private static let printable: ClosedRange<UInt8> = 0x21...0x7e

    static func kind(status: Int) -> Kind {
        switch status {
        case ok: return .success
        case tooManyRequests, serviceUnavailable: return .refused
        default: return .stopped
        }
    }

    private struct ErrorBody: Decodable {
        let error: String
    }

    /// The `error` code of a body, for the log and for a 400. Never the relay's text.
    static func errorCode(body: Data) -> RelayPairingErrorCode {
        guard let decoded = try? JSONDecoder().decode(ErrorBody.self, from: body) else { return .none }
        guard let code = RelayPairingErrorCode(rawValue: decoded.error), code.isKnown else { return .other }
        return code
    }

    private struct GrantBody: Decodable {
        let deviceCode: String
        let userCode: String
        let verificationURI: String
        let expiresIn: Int
        let interval: Int?

        enum CodingKeys: String, CodingKey {
            case deviceCode = "device_code"
            case userCode = "user_code"
            case verificationURI = "verification_uri"
            case expiresIn = "expires_in"
            case interval
        }
    }

    enum GrantError: Error, Equatable {
        case malformed
        case verificationURIRefused
    }

    /// Read the 200 of the request that starts a pairing. An interval that is missing is
    /// RFC 8628's 5 seconds; a lifetime or an interval outside what a pairing can have is
    /// brought inside it. A link that carries the code (`verification_uri_complete`) is not read.
    static func grant(body: Data, dialledHost: String) -> Result<RelayPairingGrant, GrantError> {
        guard let decoded = try? JSONDecoder().decode(GrantBody.self, from: body),
              isPrintable(decoded.deviceCode, max: maxDeviceCode), isUserCode(decoded.userCode),
              decoded.expiresIn > 0 else {
            return .failure(.malformed)
        }
        guard RelayVerificationURI.check(decoded.verificationURI, dialledHost: dialledHost,
                                         userCode: decoded.userCode) else {
            return .failure(.verificationURIRefused)
        }
        let interval = min(max(decoded.interval ?? RelayPairingWait.firstInterval, RelayPairingWait.firstInterval),
                           RelayPairingWait.maxInterval)
        return .success(RelayPairingGrant(
            deviceCode: RelaySecret(decoded.deviceCode), userCode: decoded.userCode,
            verificationURI: decoded.verificationURI,
            lifetime: min(decoded.expiresIn, RelayPairingWait.retryAfterCap), interval: interval))
    }

    private struct ApprovalBody: Decodable {
        struct Account: Decodable {
            let provider: String
            let name: String
        }
        let enrolmentToken: String
        let expiresIn: Int
        let relayHostname: String
        let account: Account

        enum CodingKeys: String, CodingKey {
            case enrolmentToken = "enrolment_token"
            case expiresIn = "expires_in"
            case relayHostname = "relay_hostname"
            case account
        }
    }

    enum ApprovalError: Error, Equatable {
        case malformed
        /// The relay answered for another name than the one dialled. The name is not kept.
        case anotherHost
    }

    /// Read the 200 of a poll. The answer must name the host that was dialled, byte for byte.
    static func approval(body: Data, dialledHost: String) -> Result<RelayPairingApproval, ApprovalError> {
        guard let decoded = try? JSONDecoder().decode(ApprovalBody.self, from: body),
              isPrintable(decoded.enrolmentToken, max: RelayTunnelLimits.maxToken), decoded.expiresIn > 0 else {
            return .failure(.malformed)
        }
        guard Array(decoded.relayHostname.utf8) == Array(dialledHost.utf8) else { return .failure(.anotherHost) }
        return .success(RelayPairingApproval(
            enrolmentToken: RelaySecret(decoded.enrolmentToken),
            tokenLifetime: min(decoded.expiresIn, RelayPairingWait.retryAfterCap),
            accountProvider: decoded.account.provider, accountName: decoded.account.name))
    }

    /// Whether `text` is a user code in the form a person is shown: groups of upper-case
    /// letters of the code alphabet with one hyphen between two groups, and nothing else.
    /// Anything else a relay puts there, an address or a sentence, is never shown as a code.
    static func isUserCode(_ text: String) -> Bool {
        let groups = text.split(separator: ApprovalCode.separator, omittingEmptySubsequences: false)
        return groups.count == userCodeGroups
            && groups.allSatisfy { $0.count == userCodeGroupLength && $0.allSatisfy(ApprovalCode.alphabet.contains) }
    }

    /// 1 to `max` bytes, each printable ASCII and no space.
    private static func isPrintable(_ text: String, max: Int) -> Bool {
        let bytes = text.utf8
        return (1...max).contains(bytes.count) && bytes.allSatisfy { printable.contains($0) }
    }
}
