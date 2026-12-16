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
// ABOUTME: What an enrolment with a relay leaves on disk: the relay's URL and the hostname the relay assigned to this Mac.
// ABOUTME: A mode 0600 file under ~/.mirroir-mcp/relay/; it holds no secret, and the enrolment token is never written.

import Foundation
import HelperLib

/// The record of an enrolment.
struct RelayEnrolment: Codable, Equatable, Sendable {
    /// The relay's URL, as `RelayEndpoint` writes it.
    let relayURL: String
    /// The hostname the relay assigned: clients reach this Mac at `https://<deviceHostname>`.
    let deviceHostname: String
    /// The CA file given at enrolment for a relay whose certificate a private authority issued, if any.
    let trustedCAFile: String?
    /// The base64url RFC 7638 thumbprint of the device key that enrolled. Public.
    let keyThumbprint: String
    let enrolledAt: Date
}

/// Reads and writes the enrolment record.
enum RelayEnrolmentStore {

    /// `~/.mirroir-mcp/relay`.
    static var defaultDirectory: String {
        PermissionPolicy.globalConfigDir + "/relay"
    }

    static let fileName = "enrolment.json"

    /// Why the record cannot be used.
    enum StoreError: LocalizedError, Equatable {
        case malformed(String)

        var errorDescription: String? {
            switch self {
            case .malformed(let path):
                return "\(path) is not an enrolment record; run `mirroir-mcp relay enroll` again."
            }
        }
    }

    static func path(in directory: String) -> String {
        directory + "/" + fileName
    }

    /// The record in `directory`, or nil when this Mac is not enrolled.
    ///
    /// - Throws: `PrivateFile.LoadError` for a file another user could have
    ///   written, `StoreError.malformed` for one that does not decode.
    static func load(from directory: String) throws -> RelayEnrolment? {
        let path = path(in: directory)
        let text: String
        do {
            text = try PrivateFile.load(path: path, minimumLength: 0)
        } catch PrivateFile.LoadError.missing {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let enrolment = try? decoder.decode(RelayEnrolment.self, from: Data(text.utf8)) else {
            throw StoreError.malformed(path)
        }
        return enrolment
    }

    /// Replace the record in `directory`, atomically, mode 0600 in a 0700 directory.
    ///
    /// - Throws: whatever `PrivateFile.replace` throws.
    static func save(_ enrolment: RelayEnrolment, to directory: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        try PrivateFile.replace(path: path(in: directory), data: try encoder.encode(enrolment))
    }
}

/// A local target for a tunnel that takes no stream: every connection is refused.
struct NoLocalTarget: LocalTargetDialing {

    private final class Refused: LocalTargetConnection {
        func read(max: Int) {}
        func write(_ bytes: [UInt8]) {}
        func shutdownWrite() {}
        func close(graceful: Bool) {}
    }

    func connect(preface: [UInt8], onEvent: @escaping @Sendable (LocalTargetEvent) -> Void) -> any LocalTargetConnection {
        onEvent(.connectFailed)
        return Refused()
    }
}
