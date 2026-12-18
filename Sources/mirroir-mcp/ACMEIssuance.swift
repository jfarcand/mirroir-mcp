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
// ABOUTME: One certificate issuance end to end: account, order, the tls-alpn-01 challenge, finalize with a fresh key's CSR,
// ABOUTME: download, and a check that the chain serves for the name with that key before anything is written.

import CryptoKit
import Foundation
import Security

/// Runs one order through to a servable certificate. The certificate's key is made here and never leaves the Mac.
enum ACMEIssuance {

    /// A certificate the authority issued, checked to serve for the name with its key.
    struct Issued: @unchecked Sendable {
        // @unchecked Sendable: `identity` wraps immutable Security objects.
        let chainPEM: String
        let keyPEM: String
        let identity: TLSIdentity
        /// The leaf in DER, for its ARI identifier.
        let leaf: [UInt8]
        let notBefore: Date
        let notAfter: Date
    }

    /// What the order is for.
    struct Request {
        let hostname: String
        let agreeToTerms: Bool
        let contact: String?
        /// The ARI identifier of the certificate this one renews, when the authority offers ARI.
        let replaces: String?
    }

    /// Order, validate, finalize and download a certificate for `request.hostname`.
    ///
    /// - Parameter recordKey: Given the public half of the certificate's fresh key before the certificate
    ///   request is sent, so a certificate logged while the order runs is known as this Mac's. When it
    ///   throws, nothing is sent and the order fails.
    /// - Throws: `ACMEError`; `validationFailed` when the authority could not validate the challenge;
    ///   whatever `recordKey` throws.
    static func run(_ request: Request, client: ACMEClient, responder: any ACMEChallengeServing,
                    session: ACMEOrderSession, now: Date = Date(),
                    recordKey: (P256.Signing.PublicKey) throws -> Void) throws -> Issued {
        session.begin(hostname: request.hostname, at: now)
        do {
            let issued = try issue(request, client: client, responder: responder, session: session,
                                   recordKey: recordKey)
            session.issued(notAfter: issued.notAfter)
            return issued
        } catch {
            session.failed(error)
            throw error
        }
    }

    private static func issue(_ request: Request, client: ACMEClient, responder: any ACMEChallengeServing,
                              session: ACMEOrderSession,
                              recordKey: (P256.Signing.PublicKey) throws -> Void) throws -> Issued {
        try client.account(agreeToTerms: request.agreeToTerms, contact: request.contact)
        let (orderURL, order) = try client.newOrder(hostname: request.hostname, replaces: request.replaces)
        session.ordered()
        for url in order.authorizations {
            try authorize(url, client: client, responder: responder, session: session)
        }
        session.validated()
        let ready = try client.awaitOrder(orderURL, while: ["pending"])
        guard ready.status == "ready" || ready.status == "valid" else {
            throw ACMEError.validationFailed(ready.error?.summary ?? "the order is \(ready.status)")
        }
        let key = P256.Signing.PrivateKey()
        // Recorded, and on disk, before the request that names it leaves the Mac.
        try recordKey(key.publicKey)
        var done = ready
        if ready.status == "ready" {
            session.finalizing()
            let csr = try ACMECertificateBuilder.certificateRequest(hostname: request.hostname, key: key)
            done = try client.finalize(ready, csr: csr)
            if done.status != "valid" { done = try client.awaitOrder(orderURL, while: ["processing", "ready"]) }
        }
        guard done.status == "valid", let certificateURL = done.certificate else {
            throw ACMEError.unexpected(done.error?.summary ?? "the order ended \(done.status) without a certificate")
        }
        return try check(chainPEM: try client.certificate(certificateURL), key: key, hostname: request.hostname)
    }

    /// Bring one authorization to valid: nothing to do when it already is, else answer its tls-alpn-01 challenge.
    private static func authorize(_ url: String, client: ACMEClient, responder: any ACMEChallengeServing,
                                  session: ACMEOrderSession) throws {
        let authorization = try client.authorization(url)
        switch authorization.status {
        case "valid":
            session.authorizationAlreadyValid()
            return
        case "pending":
            break
        default:
            throw ACMEError.validationFailed("the authorization is \(authorization.status)")
        }
        let name = authorization.identifier.value
        guard let challenge = authorization.challenges.first(where: { $0.type == ACMEMessages.tlsALPN01 }),
              let token = challenge.token else {
            throw ACMEError.noTLSALPNChallenge(name)
        }
        let keyAuthorization = ACMEJWS.keyAuthorization(token: token, accountKey: client.accountPublicKey)
        let challengeKey = P256.Signing.PrivateKey()
        let certificate = try ACMECertificateBuilder.challengeCertificate(
            hostname: name, keyAuthorizationDigest: ACMEJWS.acmeIdentifierDigest(keyAuthorization: keyAuthorization),
            key: challengeKey)
        do {
            try responder.serve(certificate: certificate, key: challengeKey)
        } catch {
            throw ACMEError.storage("the challenge certificate could not be served: \(error.localizedDescription)")
        }
        defer { responder.stop() }
        session.validating()
        try client.respond(toChallenge: challenge.url)
        let final = try client.awaitAuthorization(url)
        guard final.status == "valid" else {
            let failed = final.challenges.first { $0.type == ACMEMessages.tlsALPN01 }
            throw ACMEError.validationFailed(failed?.error?.summary ?? "the authorization is \(final.status)")
        }
    }

    /// The downloaded chain, as an identity with `key`, that names `hostname`.
    static func check(chainPEM: String, key: P256.Signing.PrivateKey, hostname: String) throws -> Issued {
        let keyPEM = key.pemRepresentation
        let identity: TLSIdentity
        do {
            identity = try TLSIdentityLoader.identity(certificatePEM: chainPEM, keyPEM: keyPEM)
        } catch {
            throw ACMEError.unusableCertificate(error.localizedDescription)
        }
        guard TLSListener.covers(identity.leaf, host: hostname) else {
            throw ACMEError.unusableCertificate("it does not name \(hostname)")
        }
        guard let notBefore = TLSListener.notBefore(identity.leaf), let notAfter = TLSListener.notAfter(identity.leaf) else {
            throw ACMEError.unusableCertificate("its validity cannot be read")
        }
        let leaf = Array(SecCertificateCopyData(identity.leaf) as Data)
        return Issued(chainPEM: chainPEM, keyPEM: keyPEM, identity: identity, leaf: leaf,
                      notBefore: notBefore, notAfter: notAfter)
    }
}
