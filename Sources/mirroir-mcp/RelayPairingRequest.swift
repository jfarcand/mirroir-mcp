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
// ABOUTME: The two form bodies a Mac sends to pair with an account on a relay, and the name it gives itself there.
// ABOUTME: RelaySecret holds the device code and the enrolment token, so neither can reach a log, an error or a debugger line.

import Foundation

/// Text that goes to the wire and nowhere else. Printing, interpolating or dumping it
/// gives a fixed word; only `reveal()` gives the bytes.
struct RelaySecret: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {

    /// What every description of a secret says.
    static let redacted = "<secret>"

    private let bytes: [UInt8]

    init(_ text: String) {
        bytes = Array(text.utf8)
    }

    /// The secret's bytes, for the request or the frame that carries them.
    func reveal() -> [UInt8] { bytes }

    var description: String { Self.redacted }
    var debugDescription: String { Self.redacted }
    var customMirror: Mirror { Mirror(self, children: [Mirror.Child]()) }
}

/// The requests of a pairing: the device authorization grant of RFC 8628, where the
/// device is this Mac and its key.
enum RelayPairingRequest {

    /// The public client every connector is.
    static let clientID = "mirroir-connector"
    /// RFC 8628 section 3.4.
    static let deviceCodeGrant = "urn:ietf:params:oauth:grant-type:device_code"
    /// The longest device name a relay takes, in bytes.
    static let maxDeviceName = 64
    /// The name of a Mac whose own name leaves nothing printable.
    static let fallbackDeviceName = "Mac"
    /// What stands for a character with no printable ASCII form.
    static let unprintable: UInt8 = UInt8(ascii: "?")
    private static let printable: ClosedRange<UInt8> = 0x20...0x7e
    /// Typographic quotes a Mac puts in its name ("Ann’s MacBook"), as their ASCII forms.
    private static let quotes: [Character: Character] = [
        "\u{2018}": "'", "\u{2019}": "'", "\u{201C}": "\"", "\u{201D}": "\"",
    ]

    /// The body of the request that starts a pairing (RFC 8628 section 3.1), with the
    /// device public key (65 bytes, uncompressed) in base64url and the name a person will see.
    static func deviceAuthorization(publicKey: [UInt8], deviceName: String) -> Data {
        Data(URLFormCodec.encodeForm([
            (name: "client_id", value: clientID),
            (name: "device_public_key", value: OAuthSecret.base64URL(publicKey)),
            (name: "device_name", value: deviceName),
        ]).utf8)
    }

    /// The body of one poll (RFC 8628 section 3.4).
    static func token(deviceCode: RelaySecret) -> Data {
        Data(URLFormCodec.encodeForm([
            (name: "grant_type", value: deviceCodeGrant),
            (name: "device_code", value: String(decoding: deviceCode.reveal(), as: UTF8.self)),
            (name: "client_id", value: clientID),
        ]).utf8)
    }

    /// The Mac's name as a relay takes it: printable ASCII, 1 to `maxDeviceName` bytes, never
    /// empty. Accents are dropped, typographic quotes become plain ones, and any other
    /// character outside ASCII becomes `?`.
    static func deviceName(from computerName: String) -> String {
        let folded = computerName.folding(options: .diacriticInsensitive, locale: nil)
        var bytes: [UInt8] = []
        for character in folded {
            let plain = quotes[character] ?? character
            if let ascii = plain.asciiValue, printable.contains(ascii) {
                bytes.append(ascii)
            } else {
                bytes.append(unprintable)
            }
        }
        let trimmed = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        let cut = String(trimmed.prefix(maxDeviceName)).trimmingCharacters(in: .whitespaces)
        return cut.isEmpty ? fallbackDeviceName : cut
    }
}
