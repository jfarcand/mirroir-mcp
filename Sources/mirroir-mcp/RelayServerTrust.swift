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
// ABOUTME: Validates a relay's certificate for the name dialled: the system roots, and an operator's own CA file beside them.
// ABOUTME: The tunnel's dial and the pairing requests share it, so neither can trust a certificate the other refuses.

import Foundation
import Security

/// The certificate check of every connection this Mac makes to a relay.
enum RelayServerTrust {

    /// Why the extra CA file is refused.
    enum TrustError: LocalizedError, Equatable {
        case noCertificate(String)

        var errorDescription: String? {
            switch self {
            case .noCertificate(let path): return "\(path) holds no PEM certificate."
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

    /// The certificates trusted beside the system roots, each in DER; empty for a public relay.
    /// Bytes, because they are shared between queues and `SecCertificate` is not
    /// `Sendable` in every SDK this builds with.
    ///
    /// - Parameter trustedCAFile: A PEM file of CA certificates of a
    ///   relay whose certificate a private authority issued, or nil to trust the system roots alone.
    /// - Throws: `TrustError`, or the file's read error.
    static func anchors(trustedCAFile: String?) throws -> [Data] {
        guard let trustedCAFile else { return [] }
        let pem = try String(contentsOfFile: trustedCAFile, encoding: .utf8)
        let anchors = (try? TLSIdentityLoader.parseCertificates(pem)) ?? []
        guard !anchors.isEmpty else { throw TrustError.noCertificate(trustedCAFile) }
        return anchors.map { SecCertificateCopyData($0) as Data }
    }

    /// Validate the relay's certificate for the name dialled: against the
    /// system roots, and the operator's own anchors when there are any.
    ///
    /// The refusal is made here, with or without anchors of the operator: the error
    /// URLSession completes with after its own refusal does not always name the
    /// certificate (a chain under an unknown root can end as a plain TLS failure).
    static func evaluate(_ challenge: URLAuthenticationChallenge, extraAnchors: [Data]) -> Answer {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return Answer(disposition: .performDefaultHandling, credential: nil, failure: nil)
        }
        let anchors = extraAnchors.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        if !anchors.isEmpty {
            SecTrustSetAnchorCertificates(trust, anchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, false)
        }
        var failure: CFError?
        guard SecTrustEvaluateWithError(trust, &failure) else {
            let detail = failure.map { CFErrorCopyDescription($0) as String } ?? untrustedChain
            return Answer(disposition: .cancelAuthenticationChallenge, credential: nil, failure: detail)
        }
        // With the system roots alone, URLSession's own checks still run on a chain that passed here.
        if anchors.isEmpty { return Answer(disposition: .performDefaultHandling, credential: nil, failure: nil) }
        return Answer(disposition: .useCredential, credential: URLCredential(trust: trust), failure: nil)
    }
}
