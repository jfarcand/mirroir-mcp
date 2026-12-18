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
// ABOUTME: Validates a relay's certificate for the name dialled: the system roots, or an operator's own CA file instead of them.
// ABOUTME: The tunnel's dial and the pairing requests share it, so neither can trust a certificate the other refuses.

import Foundation
import Security

/// The certificate check of every connection this Mac makes to a relay.
enum RelayServerTrust {

    /// Why the extra CA file is refused.
    enum TrustError: LocalizedError, Equatable {
        case noCertificate(String)
        /// The file could have been written or replaced by someone else, or is not a regular file.
        case unsafeFile(String, reason: PrivateFile.LoadError)

        var errorDescription: String? {
            switch self {
            case .noCertificate(let path): return "\(path) holds no PEM certificate."
            case .unsafeFile(let path, let reason): return Self.describe(path, reason)
            }
        }

        /// What is wrong with the CA file and its fix. A CA file is public, so
        /// only who can change it matters, not who can read it.
        private static func describe(_ path: String, _ reason: PrivateFile.LoadError) -> String {
            switch reason {
            case .missing: return "No CA file at \(path)."
            case .notRegularFile: return "\(path) is not a regular file; a symlink is refused, name the file itself."
            case .wrongOwner: return "\(path) is owned by neither you nor root."
            case .permissionsTooOpen(_, let mode):
                return "\(path) can be changed by other users (mode \(String(mode, radix: 8))). Run: chmod 644 \(path)"
            case .directoryTooOpen(let directory, let mode):
                return "\(directory) is owned by neither you nor root, or can be changed by other users "
                    + "(mode \(String(mode, radix: 8))), so the CA file in it cannot be trusted. Keep the file in a "
                    + "directory only you or root can change."
            case .tooShort, .unreadable: return "\(path) could not be read."
            }
        }
    }

    /// What to answer a server-trust challenge with.
    struct Answer {
        let disposition: URLSession.AuthChallengeDisposition
        let credential: URLCredential?
        /// Why the certificate was refused, or nil when it passed or the challenge is not about it.
        let failure: String?
    }

    /// What a refusal says when the system gives no reason.
    static let untrustedChain = "the certificate chain is not trusted"

    /// The certificates trusted instead of the system roots, each in DER; empty for a public relay.
    /// Bytes, because they are shared between queues and `SecCertificate` is not
    /// `Sendable` in every SDK this builds with.
    ///
    /// The file is read only when nobody else could have changed it: a regular
    /// file, not a symlink, owned by this user or root and writable by nobody
    /// else, in a directory only they can change. It may be readable by all.
    ///
    /// - Parameter trustedCAFile: A PEM file of CA certificates of a
    ///   relay whose certificate a private authority issued, or nil to trust the system roots alone.
    /// - Throws: `TrustError`.
    static func anchors(trustedCAFile: String?) throws -> [Data] {
        guard let trustedCAFile else { return [] }
        let contents: Data
        do {
            contents = try PrivateFile.read(path: trustedCAFile, refusing: PrivateFile.groupAndOtherWriteBits,
                                           rootMayOwn: true)
        } catch let reason as PrivateFile.LoadError {
            throw TrustError.unsafeFile(trustedCAFile, reason: reason)
        }
        let pem = String(decoding: contents, as: UTF8.self)
        let anchors = (try? TLSIdentityLoader.parseCertificates(pem)) ?? []
        guard !anchors.isEmpty else { throw TrustError.noCertificate(trustedCAFile) }
        return anchors.map { SecCertificateCopyData($0) as Data }
    }

    /// Validate the relay's certificate for the name dialled: against the
    /// system roots, or against the operator's own anchors alone when there are any.
    ///
    /// The refusal is made here, with or without anchors of the operator: the error
    /// URLSession completes with after its own refusal does not always name the
    /// certificate (a chain under an unknown root can end as a plain TLS failure).
    static func evaluate(_ challenge: URLAuthenticationChallenge, extraAnchors: [Data]) -> Answer {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return Answer(disposition: .performDefaultHandling, credential: nil, failure: nil)
        }
        if let detail = refusal(of: trust, extraAnchors: extraAnchors) {
            return Answer(disposition: .cancelAuthenticationChallenge, credential: nil, failure: detail)
        }
        // With the system roots alone, URLSession's own checks still run on a chain that passed here.
        if extraAnchors.isEmpty { return Answer(disposition: .performDefaultHandling, credential: nil, failure: nil) }
        return Answer(disposition: .useCredential, credential: URLCredential(trust: trust), failure: nil)
    }

    /// Why `trust` is refused, or nil when it passes: against the system
    /// roots, or against the operator's own anchors alone when there are any.
    /// A CA file pins the relay's authority: a certificate that a system root
    /// would accept is refused when it does not chain to the file.
    static func refusal(of trust: SecTrust, extraAnchors: [Data]) -> String? {
        let anchors = extraAnchors.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        if !anchors.isEmpty {
            SecTrustSetAnchorCertificates(trust, anchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
        }
        var failure: CFError?
        guard SecTrustEvaluateWithError(trust, &failure) else {
            return failure.map { CFErrorCopyDescription($0) as String } ?? untrustedChain
        }
        return nil
    }
}
