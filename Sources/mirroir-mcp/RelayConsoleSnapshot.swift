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
// ABOUTME: The snapshot the relay terminal app draws, field for field the JSON crates/mirroir-relay-tui/src/state.rs reads.
// ABOUTME: Rust refuses an unknown field, so every name here is spelled as state.rs spells it; nil fields are left out.

import Foundation

/// One frame of the relay terminal app. Values only. What a person reads, types or sends is in
/// it only while its screen is open: the pairing and approval codes, a guest's mark, code and
/// link. The enrolment token, the device code and the bearer token never come here.
struct RelayConsoleSnapshot: Codable, Equatable, Sendable {

    enum Screen: String, Codable, Sendable {
        case checks, pair, confirm, terms, start, connect, panel, guests
    }

    enum StepStatus: String, Codable, Sendable {
        case done, current, todo
    }

    /// The mark of a check or a row.
    enum Status: String, Codable, Sendable {
        case ok, fail, wait, info
    }

    /// Whether approval requests can reach the panel.
    enum Listening: String, Codable, Sendable {
        case on
        /// Another `auth approve` holds the one wait.
        case busy
        /// No serve answers the approval socket.
        case noServe = "no_serve"
    }

    enum MessageKind: String, Codable, Sendable {
        case error, info
    }

    struct RailStep: Codable, Equatable, Sendable {
        let label: String
        let status: StepStatus
    }

    struct Check: Codable, Equatable, Sendable {
        let name: String
        let status: Status
        let detail: String
        var fixHint: String?
        var fixURL: String?

        enum CodingKeys: String, CodingKey {
            case name, status, detail
            case fixHint = "fix_hint"
            case fixURL = "fix_url"
        }
    }

    struct Pair: Codable, Equatable, Sendable {
        let uri: String
        let code: String
        /// Seconds since the Unix epoch.
        let expiresAt: UInt64
        let fingerprint: String
        var notice: String?
        /// The account confirmed here: the code is used, and this Mac is enrolling.
        var approvedBy: String?

        enum CodingKeys: String, CodingKey {
            case uri, code, fingerprint, notice
            case expiresAt = "expires_at"
            case approvedBy = "approved_by"
        }
    }

    struct Confirm: Codable, Equatable, Sendable {
        let account: String
        let provider: String
        let host: String
        /// Seconds since the Unix epoch.
        let expiresAt: UInt64

        enum CodingKeys: String, CodingKey {
            case account, provider, host
            case expiresAt = "expires_at"
        }
    }

    struct Terms: Codable, Equatable, Sendable {
        let hostname: String
        let termsURL: String

        enum CodingKeys: String, CodingKey {
            case hostname
            case termsURL = "terms_url"
        }
    }

    /// A status row: a mark, a line of text and a muted note.
    struct Row: Codable, Equatable, Sendable {
        let status: Status
        let detail: String
        var note: String?
    }

    struct Start: Codable, Equatable, Sendable {
        let agent: Row
        let tunnel: Row
        let certificate: Row
    }

    struct Panel: Codable, Equatable, Sendable {
        let phone: Row
        let relay: Row
        let certificate: Row
        let listening: Listening
        /// Who watches or waits; nil when the iPhone is shared with nobody.
        var guests: Row?
    }

    struct Pending: Codable, Equatable, Sendable {
        let client: String
        let host: String
        let ageS: UInt64
        /// The code the person types on the client's page, as `ApprovalCode.display` groups it.
        let code: String
        /// The address the request came from.
        let address: String

        enum CodingKeys: String, CodingKey {
            case client, host, code, address
            case ageS = "age_s"
        }
    }

    struct Allowed: Codable, Equatable, Sendable {
        /// The grant a remove withdraws. Two rows can read the same; their grants differ.
        let id: String
        let client: String
        let host: String
        /// Already formatted ("Dec 16").
        let since: String
        /// When it was allowed, when it last renewed its access and when its access ends,
        /// already formatted ("Dec 16, 16:07").
        let created: String
        let renewed: String
        let ends: String
    }

    struct Message: Codable, Equatable, Sendable {
        let kind: MessageKind
        let text: String
    }

    var screen: Screen
    var version: String?
    var rail: [RailStep] = []
    var checks: [Check] = []
    var pair: Pair?
    var confirm: Confirm?
    var terms: Terms?
    var start: Start?
    var mcpURL: String?
    var panel: Panel?
    var pending: [Pending] = []
    var allowed: [Allowed] = []
    var guests: Guests?
    var message: Message?

    enum CodingKeys: String, CodingKey {
        case screen, version, rail, checks, pair, confirm, terms, start, panel, pending, allowed, guests, message
        case mcpURL = "mcp_url"
    }

    /// The snapshot as the JSON text the display draws.
    ///
    /// - Throws: `EncodingError`, which the types here cannot produce.
    func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    /// Seconds since the Unix epoch of `date`, 0 for a date before it.
    static func epochSeconds(_ date: Date) -> UInt64 {
        UInt64(max(0, date.timeIntervalSince1970.rounded(.down)))
    }
}
