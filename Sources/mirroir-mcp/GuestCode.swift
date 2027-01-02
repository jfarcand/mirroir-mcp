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
// ABOUTME: The six-digit code that lets a guest in, and the short mark their page shows so the owner knows it is theirs.
// ABOUTME: Pure. Digits only, so it can never be taken for an application's code, which is letters only.

import Foundation

/// The code of one guest's request: shown on the Mac, read out by the owner,
/// typed by the guest. The mark goes the other way first.
enum GuestCode {

    static let digits = Array("0123456789")
    static let length = 6
    /// Digits shown together.
    static let groupLength = 3

    /// Digits of a mark. 0 and 1 are left out: they are heard and read as letters.
    static let markDigits = Array("23456789")

    /// A code, from the bytes `nextByte` gives; every code is equally likely.
    static func draw(nextByte: () -> UInt8) -> String {
        String((0..<length).map { _ in pick(from: digits, nextByte: nextByte) })
    }

    /// A letter and a digit, such as `R7`. It is not a secret.
    static func mark(nextByte: () -> UInt8) -> String {
        String([pick(from: ApprovalCode.alphabet, nextByte: nextByte), pick(from: markDigits, nextByte: nextByte)])
    }

    /// `code` as it is read out: `482 719`.
    static func display(_ code: String) -> String {
        String(code.prefix(groupLength)) + " " + String(code.dropFirst(groupLength))
    }

    /// What the guest typed, as a code: spaces and hyphens removed. Nil
    /// unless six ASCII digits are left.
    static func normalized(_ typed: String) -> String? {
        let left = typed.filter { $0 != " " && $0 != "-" }
        guard left.count == length, left.allSatisfy(digits.contains) else { return nil }
        return left
    }

    /// One of `characters`. Bytes past the largest multiple of their number are
    /// thrown away, so no character is likelier than another.
    private static func pick(from characters: [Character], nextByte: () -> UInt8) -> Character {
        let limit = (Int(UInt8.max) + 1) / characters.count * characters.count
        while true {
            let byte = Int(nextByte())
            if byte < limit { return characters[byte % characters.count] }
        }
    }
}
