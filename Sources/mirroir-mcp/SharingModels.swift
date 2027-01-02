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
// ABOUTME: The values of sharing: a share, its links, the browser let in to it, and the file that holds the live ones.
// ABOUTME: Only hashes of links and browsers are kept; no link, code or cookie is ever in these values.

import Foundation
import HelperLib

/// Names one share for its whole life. Names of guests can be reused; ids cannot.
struct ShareID: Hashable, Codable, Sendable, CustomStringConvertible {
    let value: UUID

    init(_ value: UUID = UUID()) { self.value = value }

    /// The id `text` writes, in the one form `description` gives; nil otherwise.
    init?(_ text: String) {
        guard let uuid = UUID(uuidString: text), uuid.uuidString.lowercased() == text else { return nil }
        value = uuid
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let id = ShareID(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a share id")
        }
        self = id
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    var description: String { value.uuidString.lowercased() }
}

/// Who watches: one share, and the one browser let in to it.
struct GuestIdentity: Hashable, Sendable {
    let share: ShareID
    let admission: UUID
}

/// One link of a share. It can let one browser in, once.
struct ShareLink: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        /// Nobody was let in with it yet.
        case unused
        /// It let a browser in.
        case spent
        /// It was replaced, refused, or its codes were guessed wrong too often.
        case cancelled
    }

    /// The hash of the link's token.
    let hash: String
    let madeAt: Date
    let expiresAt: Date
    var state: State
}

/// The one browser let in to a share. A new one gets a new id, so nothing
/// issued to the browser before it is good any more.
struct ShareAdmission: Codable, Equatable, Sendable {
    let id: UUID
    /// The hash of the browser's cookie.
    let browserHash: String
    /// What the browser says it is, such as "Safari on Mac".
    let label: String
    let admittedAt: Date
}

/// The iPhone shared with one named person, who can only watch.
struct Share: Codable, Equatable, Sendable {
    let id: ShareID
    let name: String
    let createdAt: Date
    var endsAt: Date
    /// Newest last, at most `TimingConstants.sharingLinksPerShare`.
    var links: [ShareLink]
    var admission: ShareAdmission?
}

/// The persisted form of `shares.json`: the live shares and nothing else. An
/// ended share is not in it, so no later change of the clock revives one.
struct SharesFile: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = SharesFile.currentVersion
    var shares: [Share] = []
}
