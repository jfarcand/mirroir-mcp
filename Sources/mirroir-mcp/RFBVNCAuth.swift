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
// ABOUTME: Classic VNC Authentication (RFB security type 2): a random 16-byte challenge, DES-ECB under the password, constant-time check.
// ABOUTME: The DES key is the first 8 password bytes, zero padded, each byte bit-reversed as rfbproto specifies; DES runs through CommonCrypto.

import CommonCrypto
import Foundation
import Security

/// Why a VNC Authentication step could not run.
enum RFBVNCAuthError: Error, Equatable, Sendable {
    /// The system random generator failed.
    case randomUnavailable(status: Int32)
    /// CommonCrypto refused the DES operation.
    case cipherFailed(status: Int32)
    /// A challenge or response was not 16 bytes.
    case wrongLength(Int)
    /// An empty password gives an all-zero DES key, which any client can
    /// compute: it would be security type None in practice.
    case emptyPassword
}

/// VNC Authentication. DES is weak and the password is at most 8 bytes, so
/// this type only guards a loopback port reached through ssh or Tailscale;
/// the browser path authenticates with the full serve token instead.
enum RFBVNCAuth {
    /// Bytes in a challenge and in a response.
    static let challengeLength = 16
    /// Password bytes that take part in the key; the rest are ignored.
    static let keyLength = 8

    /// A fresh challenge from `SecRandomCopyBytes`.
    static func makeChallenge() throws -> [UInt8] {
        var challenge = [UInt8](repeating: 0, count: challengeLength)
        let status = challenge.withUnsafeMutableBytes { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, challengeLength, base)
        }
        guard status == errSecSuccess else { throw RFBVNCAuthError.randomUnavailable(status: status) }
        return challenge
    }

    /// The DES key for a password: its first 8 bytes (UTF-8), zero padded,
    /// with each byte's bits reversed. rfbproto: "The lowest bit of each byte
    /// is considered the first bit and the highest discarded as parity. This
    /// is the reverse order of most implementations of DES."
    static func key(forPassword password: String) -> [UInt8] {
        var bytes = Array(password.utf8.prefix(keyLength))
        bytes.append(contentsOf: repeatElement(0, count: keyLength - bytes.count))
        return bytes.map(reverseBits)
    }

    /// `byte` with bit 0 and bit 7 swapped, 1 and 6, and so on.
    static func reverseBits(_ byte: UInt8) -> UInt8 {
        var input = byte
        var output: UInt8 = 0
        for _ in 0..<8 {
            output = output << 1 | input & 1
            input >>= 1
        }
        return output
    }

    /// The response a client holding `password` sends for `challenge`: each
    /// 8-byte half encrypted independently (DES-ECB, no padding).
    static func response(challenge: [UInt8], password: String) throws -> [UInt8] {
        guard challenge.count == challengeLength else { throw RFBVNCAuthError.wrongLength(challenge.count) }
        return try desECBEncrypt(challenge, key: key(forPassword: password))
    }

    /// True when `response` is what `password` gives for `challenge`. The
    /// comparison takes the same time wherever the bytes differ.
    static func verify(response: [UInt8], challenge: [UInt8], password: String) throws -> Bool {
        guard response.count == challengeLength else { return false }
        let expected = try self.response(challenge: challenge, password: password)
        return constantTimeEqual(expected, response)
    }

    /// Equality whose running time depends only on the lengths.
    static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices { difference |= lhs[index] ^ rhs[index] }
        return difference == 0
    }

    /// DES-ECB encryption of a whole number of 8-byte blocks.
    static func desECBEncrypt(_ plaintext: [UInt8], key: [UInt8]) throws -> [UInt8] {
        guard key.count == kCCKeySizeDES else { throw RFBVNCAuthError.wrongLength(key.count) }
        guard plaintext.count % kCCBlockSizeDES == 0 else { throw RFBVNCAuthError.wrongLength(plaintext.count) }
        var output = [UInt8](repeating: 0, count: plaintext.count)
        var written = 0
        let status = key.withUnsafeBytes { keyBuffer in
            plaintext.withUnsafeBytes { inputBuffer in
                output.withUnsafeMutableBytes { outputBuffer in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode),
                            keyBuffer.baseAddress, kCCKeySizeDES, nil,
                            inputBuffer.baseAddress, plaintext.count,
                            outputBuffer.baseAddress, outputBuffer.count, &written)
                }
            }
        }
        guard status == kCCSuccess, written == plaintext.count else {
            throw RFBVNCAuthError.cipherFailed(status: status)
        }
        return output
    }
}
