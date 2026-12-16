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
// ABOUTME: The ACME resources the client reads and writes (RFC 8555 section 7.1, RFC 9773 renewal information),
// ABOUTME: and the errors an issuance ends with. Unknown fields are ignored, as the RFC asks of clients.

import Foundation

/// The JSON objects of an ACME exchange.
enum ACMEMessages {

    /// The directory (RFC 8555 section 7.1.1).
    struct Directory: Decodable, Equatable, Sendable {
        let newNonce: String
        let newAccount: String
        let newOrder: String
        /// ACME Renewal Information (RFC 9773), when the authority offers it.
        let renewalInfo: String?
        let meta: Meta?

        struct Meta: Decodable, Equatable, Sendable {
            let termsOfService: String?
            let externalAccountRequired: Bool?
        }
    }

    /// An identifier of an order or an authorization.
    struct Identifier: Codable, Equatable, Sendable {
        let type: String
        let value: String

        static func dns(_ name: String) -> Identifier { Identifier(type: "dns", value: name) }
    }

    /// The newAccount request (RFC 8555 section 7.3).
    struct NewAccount: Encodable {
        let termsOfServiceAgreed: Bool
        let contact: [String]?
        /// Set to look up the account of a key without creating one.
        let onlyReturnExisting: Bool?
    }

    /// The newOrder request; `replaces` names the certificate an ARI renewal replaces.
    struct NewOrder: Encodable {
        let identifiers: [Identifier]
        let replaces: String?
    }

    /// The finalize request.
    struct Finalize: Encodable {
        let csr: String
    }

    /// An order (RFC 8555 section 7.1.3).
    struct Order: Decodable, Equatable, Sendable {
        let status: String
        let authorizations: [String]
        let finalize: String
        let certificate: String?
        let error: Problem?
    }

    /// An authorization (RFC 8555 section 7.1.4).
    struct Authorization: Decodable, Equatable, Sendable {
        let status: String
        let identifier: Identifier
        let challenges: [Challenge]
    }

    /// A challenge (RFC 8555 section 8).
    struct Challenge: Decodable, Equatable, Sendable {
        let type: String
        let url: String
        let status: String
        let token: String?
        let error: Problem?
    }

    /// A problem document (RFC 7807, RFC 8555 section 6.7).
    struct Problem: Codable, Equatable, Sendable {
        let type: String?
        let detail: String?
        let status: Int?

        /// The problem type without the ACME namespace, e.g. `badNonce`.
        var shortType: String {
            let type = type ?? "unknown"
            return type.hasPrefix(namespace) ? String(type.dropFirst(namespace.count)) : type
        }

        private var namespace: String { "urn:ietf:params:acme:error:" }

        /// One line: the type and the detail, which the authority wrote for people.
        var summary: String {
            guard let detail, !detail.isEmpty else { return shortType }
            return "\(shortType): \(detail)"
        }
    }

    /// ACME Renewal Information (RFC 9773 section 4.2).
    struct RenewalInfo: Decodable, Equatable, Sendable {
        let suggestedWindow: Window

        struct Window: Decodable, Equatable, Sendable {
            let start: Date
            let end: Date
        }
    }

    /// The challenge type this client answers.
    static let tlsALPN01 = "tls-alpn-01"

    /// A decoder for ACME's RFC 3339 dates, with or without fractional seconds.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { container in
            let text = try container.singleValueContainer().decode(String.self)
            guard let date = parseDate(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath,
                                                        debugDescription: "not an RFC 3339 date"))
            }
            return date
        }
        return decoder
    }

    /// An RFC 3339 date, or nil.
    static func parseDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}

/// Why an issuance did not end with a certificate. Each description is one log line; none holds a secret.
enum ACMEError: LocalizedError, Equatable {
    /// No answer came back from the authority.
    case transport(String)
    /// The authority refused a request with a problem document.
    case problem(ACMEMessages.Problem, status: Int)
    /// An answer the protocol does not allow at that point.
    case unexpected(String)
    /// The authority asks for terms of service the user has not agreed to.
    case termsNotAgreed(String?)
    /// The authority wants an external account binding, which this client has no credentials for.
    case externalAccountRequired
    /// No tls-alpn-01 challenge was offered for the name.
    case noTLSALPNChallenge(String)
    /// The authorization or the order ended invalid.
    case validationFailed(String)
    /// Polling ran past its limit.
    case timedOut(String)
    /// The certificate came back but does not serve for the name with the key the CSR named.
    case unusableCertificate(String)
    /// The account key or the certificate files could not be read or written.
    case storage(String)

    var errorDescription: String? {
        switch self {
        case .transport(let detail): return "no answer from the ACME directory: \(detail)"
        case .problem(let problem, let status): return "the ACME server refused (HTTP \(status)): \(problem.summary)"
        case .unexpected(let detail): return "unexpected ACME answer: \(detail)"
        case .termsNotAgreed(let url):
            return "the ACME server asks you to agree to its terms of service"
                + (url.map { " (\($0))" } ?? "") + ": pass --acme-agree-tos (or set acmeAgreeTOS) once you have"
        case .externalAccountRequired:
            return "the ACME server requires an external account binding, which mirroir does not support"
        case .noTLSALPNChallenge(let name): return "the ACME server offered no tls-alpn-01 challenge for \(name)"
        case .validationFailed(let detail): return "validation failed: \(detail)"
        case .timedOut(let stage): return "timed out waiting for the \(stage)"
        case .unusableCertificate(let detail): return "the issued certificate cannot be served: \(detail)"
        case .storage(let detail): return "ACME files: \(detail)"
        }
    }

    /// Whether the failure counts against the authority's failed-validation limit
    /// (5 per identifier per account per hour at Let's Encrypt).
    var isFailedValidation: Bool {
        if case .validationFailed = self { return true }
        return false
    }
}
