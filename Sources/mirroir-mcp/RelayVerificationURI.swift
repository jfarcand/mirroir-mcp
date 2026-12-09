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
// ABOUTME: Checks the sign-in address a relay names when a pairing starts, before a person is shown it.
// ABOUTME: Only an https page on the very host that was dialled passes, and never an address that carries the user code.

import Foundation

/// The check of a pairing's `verification_uri` (RFC 8628 section 3.2). Done on the bytes,
/// not with a URL parser: what a parser forgives, a browser may read another way.
enum RelayVerificationURI {

    /// The longest address shown.
    static let maxLength = 255
    static let scheme = "https://"
    private static let printable: ClosedRange<UInt8> = 0x21...0x7e
    /// The bytes that end the authority of a URI.
    private static let authorityEnds: Set<UInt8> = [UInt8(ascii: "/"), UInt8(ascii: "?"), UInt8(ascii: "#")]
    private static let percent = UInt8(ascii: "%")
    private static let upperCase: ClosedRange<UInt8> = 0x41...0x5a
    private static let lowerCase: ClosedRange<UInt8> = 0x61...0x7a
    private static let caseBit: UInt8 = 0x20

    /// Whether `text` is an https page of `dialledHost` that is safe to show beside `userCode`.
    ///
    /// Refused: another scheme or host, user-info, a port, a backslash, a fragment, a query,
    /// a percent-encoded byte, a byte that is not printable ASCII, and a path whose letters,
    /// read in a row in any letter case, hold the letters of the user code: so no grouping,
    /// separator or encoding carries the code.
    static func check(_ text: String, dialledHost: String, userCode: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count <= maxLength, bytes.allSatisfy({ printable.contains($0) }),
              !bytes.contains(UInt8(ascii: "\\")), text.hasPrefix(scheme) else { return false }
        let rest = bytes.dropFirst(scheme.utf8.count)
        let authority = rest.prefix { !authorityEnds.contains($0) }
        guard !dialledHost.isEmpty, Array(authority) == Array(dialledHost.utf8) else { return false }
        let path = rest.dropFirst(authority.count)
        guard path.isEmpty || path.first == UInt8(ascii: "/") else { return false }
        guard !path.contains(UInt8(ascii: "?")), !path.contains(UInt8(ascii: "#")),
              !path.contains(percent) else { return false }
        let code = letters(of: userCode.utf8)
        return code.isEmpty || !letters(of: path).contains(code)
    }

    /// The ASCII letters of `bytes`, in lower case, as text.
    private static func letters<Bytes: Sequence>(of bytes: Bytes) -> String where Bytes.Element == UInt8 {
        String(decoding: bytes.compactMap { byte -> UInt8? in
            if lowerCase.contains(byte) { return byte }
            return upperCase.contains(byte) ? byte | caseBit : nil
        }, as: UTF8.self)
    }
}
