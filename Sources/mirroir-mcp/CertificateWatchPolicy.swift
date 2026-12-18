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
// ABOUTME: The certificate watch's rules: reads a Cert Spotter reply, judges each logged certificate for the relay hostname
// ABOUTME: as this Mac's or foreign, and says when the next check goes out. Pure: the clock and the random draw are passed in.

import Foundation

/// Why one check of the public logs did not finish. None of them stops serving.
enum CertificateWatchError: LocalizedError, Equatable, Sendable {
    /// No answer came back.
    case transport(String)
    /// The monitor asked for fewer requests, for `retryAfter` seconds when it said.
    case rateLimited(retryAfter: TimeInterval?)
    /// Any other HTTP status.
    case httpStatus(Int)
    /// A reply that does not read as a list of issuances.
    case malformed(String)
    /// The record of this Mac's certificate keys cannot be read.
    case keyRecord(String)

    var errorDescription: String? {
        switch self {
        case .transport(let detail): return "Cert Spotter did not answer: \(detail)"
        case .rateLimited(let retryAfter):
            return "Cert Spotter asked for fewer requests"
                + (retryAfter.map { " (retry after \(Int($0)) s)" } ?? "")
        case .httpStatus(let status): return "Cert Spotter answered HTTP \(status)"
        case .malformed(let detail): return "Cert Spotter's reply could not be read: \(detail)"
        case .keyRecord(let detail): return "the record of this Mac's certificate keys cannot be read: \(detail)"
        }
    }
}

/// Decides what a Certificate Transparency reply means for the relay hostname.
enum CertificateWatchPolicy {

    /// One certificate logged for the hostname, as Cert Spotter describes it.
    struct Issuance: Decodable, Equatable, Sendable {
        /// Cert Spotter's identifier, which orders issuances and pages through them.
        let id: String
        /// SHA-256 of the certificate, lowercase hex.
        let certSHA256: String
        /// SHA-256 of the DER SubjectPublicKeyInfo of its key, lowercase hex.
        let pubkeySHA256: String
        let dnsNames: [String]
        let notBefore: Date
        let notAfter: Date

        enum CodingKeys: String, CodingKey {
            case id
            case certSHA256 = "cert_sha256"
            case pubkeySHA256 = "pubkey_sha256"
            case dnsNames = "dns_names"
            case notBefore = "not_before"
            case notAfter = "not_after"
        }
    }

    /// One page of a reply.
    struct Page: Equatable, Sendable {
        let issuances: [Issuance]
        /// The monitor said no request is left in its window: nothing more is asked until the next check.
        let rateLimitReached: Bool
    }

    /// How one issuance was judged.
    enum Verdict: Equatable, Sendable {
        /// Its key is one this Mac made, or one its owner accepted.
        case ours
        /// First check only: logged before the watch existed and already expired.
        case expiredBeforeWatch
        /// First check only: issued in the minutes of an order this Mac recorded as issued.
        case issuedToThisMac
        /// First check only: for exactly the hostname, still valid, and issued before the certificate this Mac
        /// serves now. It is the certificate that one renewed, whose order the history no longer holds.
        case issuedBeforeInstalled
        /// It names no name that covers the hostname.
        case otherName
        /// A certificate for the hostname this Mac did not order.
        case foreign
    }

    /// How a check ended, for the time of the next one.
    enum CheckEnd: Equatable, Sendable {
        case completed
        /// The monitor's window is used up, or it answered 429 with this Retry-After.
        case rateLimited(retryAfter: TimeInterval?)
        case failed
    }

    // MARK: - Timing

    /// Seconds between two checks.
    static let checkInterval: TimeInterval = 3_600
    /// The first check goes out at least this long after serve starts, once the tunnel has had time to come up.
    static let firstCheckDelay: TimeInterval = 60
    /// The first check is put off by a draw from this range, so each Mac checks at its own minute of the hour,
    /// as SSLMate asks, even when many Macs start together after a release.
    static let firstCheckSpread: ClosedRange<TimeInterval> = 0...checkInterval
    /// Every wait is lengthened by a draw from this range, so Macs behind one address do not ask together.
    static let jitter: ClosedRange<TimeInterval> = 0...300
    /// The longest Retry-After honoured; a longer one is read as this.
    static let maxRetryAfter: TimeInterval = 24 * 3_600
    /// A last check older than this, with no failure since, means the watch has stopped running:
    /// serve is not running with the relay, or a check is stuck.
    static let staleAfter: TimeInterval = 3 * checkInterval
    /// Pages one check reads at most; the rest waits for the next check, from the saved cursor.
    static let maxPagesPerCheck = 10

    // MARK: - First check

    /// How far before the start of its order a certificate's not-before may fall: Let's Encrypt
    /// dates a certificate about an hour before it signs it (measured: 58 minutes).
    static let issuerBackdate: TimeInterval = 3_600
    /// Slack on both sides of an order: its own duration, validation retries and clock drift.
    static let orderSlack: TimeInterval = 15 * 60

    /// The HTTP statuses Cert Spotter's replies are judged by.
    enum HTTPStatus {
        static let ok = 200
        static let tooManyRequests = RelayReconnectPolicy.HTTPStatus.tooManyRequests
    }

    /// Hex characters of a SHA-256.
    static let sha256HexLength = 64

    /// The wait before the check after one that ended with `end`, before jitter.
    static func delay(after end: CheckEnd) -> TimeInterval {
        switch end {
        case .completed, .failed:
            return checkInterval
        case .rateLimited(let retryAfter):
            return max(checkInterval, min(retryAfter ?? 0, maxRetryAfter))
        }
    }

    /// The issuances of a reply.
    ///
    /// - Throws: `CertificateWatchError.rateLimited` for a 429, `.httpStatus` for any other status but 200,
    ///   `.malformed` when the body is not a list of well-formed issuances: one bad entry refuses the page.
    static func page(of response: CertificateLogResponse, now: Date) throws -> Page {
        switch response.status {
        case HTTPStatus.ok:
            break
        case HTTPStatus.tooManyRequests:
            throw CertificateWatchError.rateLimited(retryAfter: retryAfter(response.header("Retry-After"), now: now))
        default:
            throw CertificateWatchError.httpStatus(response.status)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { container in
            let text = try container.singleValueContainer().decode(String.self)
            guard let date = ACMEMessages.parseDate(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath,
                                                        debugDescription: "not an ISO 8601 date"))
            }
            return date
        }
        let decoded: [Issuance]
        do {
            decoded = try decoder.decode([Issuance].self, from: response.body)
        } catch {
            throw CertificateWatchError.malformed("not a list of issuances")
        }
        let issuances = try decoded.map(normalized)
        let remaining = response.header("X-RateLimit-Remaining").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return Page(issuances: issuances, rateLimitReached: remaining == 0)
    }

    /// The issuance with its digests lowercased, refused when one is not a SHA-256 in hex.
    private static func normalized(_ issuance: Issuance) throws -> Issuance {
        let cert = issuance.certSHA256.lowercased()
        let key = issuance.pubkeySHA256.lowercased()
        guard isSHA256Hex(cert), isSHA256Hex(key), !issuance.id.isEmpty else {
            throw CertificateWatchError.malformed("an issuance without a usable id or digest")
        }
        return Issuance(id: issuance.id, certSHA256: cert, pubkeySHA256: key, dnsNames: issuance.dnsNames,
                        notBefore: issuance.notBefore, notAfter: issuance.notAfter)
    }

    /// Whether `text` is a SHA-256 in lowercase hex.
    static func isSHA256Hex(_ text: String) -> Bool {
        text.count == sha256HexLength && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// Seconds a Retry-After value asks to wait: a number of seconds or an HTTP date. Nil when absent or unreadable.
    static func retryAfter(_ value: String?, now: Date) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value), seconds >= 0 { return min(seconds, maxRetryAfter) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }
        return min(max(0, date.timeIntervalSince(now)), maxRetryAfter)
    }

    /// Whether the DNS name `name` of a certificate covers `hostname`: the same name, or a wildcard
    /// for its parent (`*.relay.example` covers `abc.relay.example`, not `x.abc.relay.example`).
    static func covers(_ name: String, hostname: String) -> Bool {
        let name = name.lowercased()
        let hostname = hostname.lowercased()
        if name == hostname { return true }
        guard name.hasPrefix("*."), let dot = hostname.firstIndex(of: ".") else { return false }
        return name.dropFirst(2) == hostname[hostname.index(after: dot)...]
    }

    /// The first-check evidence that excuses a certificate logged before the watch existed.
    struct Baseline: Equatable, Sendable {
        /// When the orders this Mac recorded as issued for the hostname started.
        var issuedOrders: [Date] = []
        /// The not-before of the certificate installed for the hostname, nil when none is.
        var installedNotBefore: Date?
    }

    /// Judge `issuance`.
    ///
    /// - Parameters:
    ///   - knownKeys: SPKI SHA-256s, lowercase hex, of the keys this Mac made for the hostname and those its owner accepted.
    ///   - baseline: The evidence of the first check, nil after it: only then are certificates logged before the
    ///     watch existed excused, when expired, matched to an order recorded as issued, or for exactly the hostname
    ///     and issued before the certificate installed now.
    static func verdict(_ issuance: Issuance, hostname: String, knownKeys: Set<String>, baseline: Baseline?,
                        now: Date) -> Verdict {
        guard issuance.dnsNames.contains(where: { covers($0, hostname: hostname) }) else { return .otherName }
        if knownKeys.contains(issuance.pubkeySHA256) { return .ours }
        guard let baseline else { return .foreign }
        if issuance.notAfter <= now { return .expiredBeforeWatch }
        let matched = baseline.issuedOrders.contains { start in
            issuance.notBefore >= start - issuerBackdate - orderSlack && issuance.notBefore <= start + orderSlack
        }
        if matched { return .issuedToThisMac }
        // This Mac orders one name only; a wildcard or a certificate with other names is never one of its own.
        let exactName = issuance.dnsNames.map { $0.lowercased() } == [hostname.lowercased()]
        if exactName, let installed = baseline.installedNotBefore, issuance.notBefore < installed {
            return .issuedBeforeInstalled
        }
        return .foreign
    }

    /// The issuances of `page` that are foreign, in order.
    static func foreign(_ issuances: [Issuance], hostname: String, knownKeys: Set<String>, baseline: Baseline?,
                        now: Date) -> [Issuance] {
        issuances.filter {
            verdict($0, hostname: hostname, knownKeys: knownKeys, baseline: baseline, now: now) == .foreign
        }
    }
}
