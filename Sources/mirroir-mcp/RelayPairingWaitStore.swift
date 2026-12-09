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
// ABOUTME: Remembers across runs until when a relay asked this Mac not to start another pairing.
// ABOUTME: A mode 0600 file under ~/.mirroir-mcp/relay/; it holds the relay's URL and a time, and no secret.

import Foundation

/// The "not before" of a relay that refused to start a pairing, so a second run of the
/// command does not send what the first was told to hold back.
enum RelayPairingWaitStore {

    struct Record: Codable, Equatable {
        let relayURL: String
        let notBefore: Date
    }

    static let fileName = "pairing-wait.json"

    static func path(in directory: String) -> String {
        directory + "/" + fileName
    }

    /// The time before which no pairing with `relayURL` starts, or nil when none is stored
    /// for it. A file that cannot be read or is another relay's says nothing.
    static func notBefore(for relayURL: String, in directory: String) -> Date? {
        guard let text = try? PrivateFile.load(path: path(in: directory), minimumLength: 0) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let record = try? decoder.decode(Record.self, from: Data(text.utf8)),
              record.relayURL == relayURL else { return nil }
        return record.notBefore
    }

    /// Store `notBefore` for `relayURL`, replacing what was stored.
    ///
    /// - Throws: whatever `PrivateFile.replace` throws.
    static func save(notBefore: Date, for relayURL: String, in directory: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        try PrivateFile.replace(path: path(in: directory),
                                data: try encoder.encode(Record(relayURL: relayURL, notBefore: notBefore)))
    }

    /// Forget the stored time; no error when there is none.
    static func clear(in directory: String) {
        try? FileManager.default.removeItem(atPath: path(in: directory))
    }
}
