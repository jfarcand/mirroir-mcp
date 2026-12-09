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
// ABOUTME: The code `auth approve` shows on the Mac and the owner types on the request's page: alphabet, draw, display, reading.
// ABOUTME: Pure. Twenty consonants (RFC 8628 section 6.1), every one equally likely, so a code spells no word.

import Foundation

/// The approval code of one waiting authorization request.
enum ApprovalCode {

    /// The letters a code is made of: the consonants RFC 8628 section 6.1
    /// suggests, which leave out the vowels and Y.
    static let alphabet = Array("BCDFGHJKLMNPQRSTVWXZ")

    /// Random bytes at or above this are discarded, so every letter is equally
    /// likely: the largest multiple of the alphabet's size a byte can hold.
    static let rejectionThreshold = (Int(UInt8.max) + 1) / alphabet.count * alphabet.count

    /// Letters shown together, between two hyphens.
    static let groupLength = 4

    /// The hyphen between two groups.
    static let separator: Character = "-"

    /// A code of `length` letters, from the bytes `nextByte` gives.
    static func draw(length: Int, nextByte: () -> UInt8) -> String {
        var letters: [Character] = []
        letters.reserveCapacity(length)
        while letters.count < length {
            let byte = Int(nextByte())
            guard byte < rejectionThreshold else { continue }
            letters.append(alphabet[byte % alphabet.count])
        }
        return String(letters)
    }

    /// `code` as the terminal shows it: groups of `groupLength` letters with a hyphen between.
    static func display(_ code: String) -> String {
        var shown = ""
        for (index, letter) in code.enumerated() {
            if index > 0, index.isMultiple(of: groupLength) { shown.append(separator) }
            shown.append(letter)
        }
        return shown
    }

    /// What the owner typed, as a code: hyphens and spaces removed, ASCII
    /// letters in upper case. Nil unless `length` letters of the alphabet are left.
    static func normalized(_ typed: String, length: Int) -> String? {
        let letters = typed.filter { $0 != separator && $0 != " " }
            .map { $0.isASCII ? Character($0.uppercased()) : $0 }
        guard letters.count == length, letters.allSatisfy(alphabet.contains) else { return nil }
        return String(letters)
    }
}
