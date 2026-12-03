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
// ABOUTME: Turns a PEM certificate chain and an EC private key into the TLS identity a Network.framework listener serves.
// ABOUTME: Entirely in memory: nothing is imported into the keychain, so renewals leave no items behind and launchd never prompts.

import CryptoKit
import Foundation
import Network
import Security

/// A server identity ready for `sec_protocol_options_set_local_identity`,
/// with the certificates it was built from.
struct TLSIdentity: @unchecked Sendable {
    /// The identity and the intermediates clients receive with it.
    let identity: sec_identity_t
    /// The certificate the identity presents.
    let leaf: SecCertificate
    /// The certificates sent after the leaf, in file order.
    let intermediates: [SecCertificate]
}

/// Loads the files an ACME client writes (`fullchain.pem`, `privkey.pem`).
/// The key must be EC P-256 or P-384, in PKCS#8 or SEC1 PEM; RSA keys are
/// refused with a message that names the fix.
enum TLSIdentityLoader {

    /// The PEM armor of a certificate block.
    static let certificateBegin = "-----BEGIN CERTIFICATE-----"
    static let certificateEnd = "-----END CERTIFICATE-----"

    /// Why an identity could not be built. Each description names the fix.
    enum LoadError: LocalizedError, Equatable {
        case unreadableCertificate(String)
        case missingKey(String)
        case noCertificate
        case malformedCertificate(index: Int)
        case unsupportedKey
        case certificateKeyUnreadable
        case keyDoesNotMatchCertificate
        case identityUnavailable

        var errorDescription: String? {
            switch self {
            case .unreadableCertificate(let path):
                return "The certificate file \(path) could not be read."
            case .missingKey(let path):
                return "No private key at \(path). Copy the key your ACME client wrote there, readable by you "
                    + "alone (install -m 0600), or pass --tls-key with its path."
            case .noCertificate:
                return "The certificate file holds no PEM certificate."
            case .malformedCertificate(let index):
                return "Certificate \(index + 1) in the chain is not a valid X.509 certificate."
            case .unsupportedKey:
                return "The private key is not an EC P-256 or P-384 key in PEM form. RSA keys are not served: "
                    + "ask the ACME client for an EC key (certbot --key-type ecdsa)."
            case .certificateKeyUnreadable:
                return "The certificate's public key cannot be read; it may name its curve by explicit "
                    + "parameters instead of a named curve. Reissue it with a named-curve key."
            case .keyDoesNotMatchCertificate:
                return "The private key does not belong to the first certificate in the chain."
            case .identityUnavailable:
                return "The certificate and key could not be combined into a TLS identity."
            }
        }
    }

    /// Build an identity from the certificate chain at `certificatePath` and
    /// the key at `keyPath`. The key file must pass `PrivateFile.load`'s
    /// rules: a regular file the user owns, readable by nobody else.
    ///
    /// - Throws: `LoadError` (`missingKey` when there is no key file), or
    ///   `PrivateFile.LoadError` for a key file that cannot be trusted.
    static func load(certificatePath: String, keyPath: String) throws -> TLSIdentity {
        guard let chain = try? String(contentsOfFile: certificatePath, encoding: .utf8) else {
            throw LoadError.unreadableCertificate(certificatePath)
        }
        let key: String
        do {
            key = try PrivateFile.load(path: keyPath, minimumLength: 1)
        } catch PrivateFile.LoadError.missing {
            throw LoadError.missingKey(keyPath)
        }
        return try identity(certificatePEM: chain, keyPEM: key)
    }

    /// Build an identity from PEM text: the leaf first, then its intermediates.
    ///
    /// - Throws: `LoadError`.
    static func identity(certificatePEM: String, keyPEM: String) throws -> TLSIdentity {
        let certificates = try parseCertificates(certificatePEM)
        guard let leaf = certificates.first else { throw LoadError.noCertificate }
        let key = try privateKey(keyPEM)

        // SecIdentityCreate raises an Objective-C exception, which Swift
        // cannot catch, when the certificate's key cannot be read; checking
        // first turns that into an error.
        guard let certificateKey = SecCertificateCopyKey(leaf),
              let certificatePublic = SecKeyCopyExternalRepresentation(certificateKey, nil) as Data? else {
            throw LoadError.certificateKeyUnreadable
        }
        guard certificatePublic == key.publicX963 else { throw LoadError.keyDoesNotMatchCertificate }

        var error: Unmanaged<CFError>?
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        ]
        guard let secKey = SecKeyCreateWithData(key.privateX963 as CFData, attributes as CFDictionary, &error),
              let identity = createIdentity(leaf, secKey) else {
            throw LoadError.identityUnavailable
        }
        let intermediates = Array(certificates.dropFirst())
        guard let served = sec_identity_create_with_certificates(identity, intermediates as CFArray) else {
            throw LoadError.identityUnavailable
        }
        return TLSIdentity(identity: served, leaf: leaf, intermediates: intermediates)
    }

    /// `SecIdentityCreate(allocator, certificate, privateKey)`, retained.
    private typealias IdentityCreate = @convention(c) (CFAllocator?, SecCertificate, SecKey) -> Unmanaged<SecIdentity>?

    /// The `dlsym` handle that searches every image already loaded (`RTLD_DEFAULT`).
    private static var everyLoadedImage: UnsafeMutableRawPointer? { UnsafeMutableRawPointer(bitPattern: -2) }

    /// The identity pairing `certificate` with `key`, or nil when the two do
    /// not belong together. `SecIdentityCreate` is exported by Security.framework
    /// on every supported macOS (API_AVAILABLE macOS 10.12), but SDKs before
    /// macOS 26.2 do not declare it in `SecIdentity.h`, so a build with the
    /// macOS 15 SDK cannot call it by name. Resolving the exported symbol keeps
    /// the C calling convention and builds with every SDK.
    static func createIdentity(_ certificate: SecCertificate, _ key: SecKey) -> SecIdentity? {
        guard let symbol = dlsym(everyLoadedImage, "SecIdentityCreate") else { return nil }
        let create = unsafeBitCast(symbol, to: IdentityCreate.self)
        return create(nil, certificate, key)?.takeRetainedValue()
    }

    /// Every `CERTIFICATE` block in `pem`, in order. Other blocks are skipped.
    ///
    /// - Throws: `LoadError.malformedCertificate` for a block that does not decode.
    static func parseCertificates(_ pem: String) throws -> [SecCertificate] {
        var certificates: [SecCertificate] = []
        var body: [String]?
        for rawLine in pem.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line == certificateBegin {
                body = []
            } else if line == certificateEnd, let lines = body {
                guard let der = Data(base64Encoded: lines.joined()),
                      let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
                    throw LoadError.malformedCertificate(index: certificates.count)
                }
                certificates.append(certificate)
                body = nil
            } else if body != nil {
                body?.append(line)
            }
        }
        return certificates
    }

    /// An EC private key in the two raw forms the Security framework takes.
    struct ECKey: Equatable {
        /// `04 || X || Y || K`, what `SecKeyCreateWithData` reads for a private key.
        let privateX963: Data
        /// `04 || X || Y`, what a certificate's public key exports as.
        let publicX963: Data
    }

    /// Parse a P-256 or P-384 key from PKCS#8 or SEC1 PEM. The scalar is read
    /// from the key's DER structure, so a key written with its leading zero
    /// byte dropped (LibreSSL does this for about one key in two hundred)
    /// loads like any other.
    ///
    /// - Throws: `LoadError.unsupportedKey` for anything else.
    static func privateKey(_ pem: String) throws -> ECKey {
        guard let scalar = ECPrivateKeyDER.scalar(pem: pem) else { throw LoadError.unsupportedKey }
        switch scalar.curve {
        case .p256:
            guard let key = try? P256.Signing.PrivateKey(rawRepresentation: scalar.bytes) else {
                throw LoadError.unsupportedKey
            }
            return ECKey(privateX963: key.x963Representation, publicX963: key.publicKey.x963Representation)
        case .p384:
            guard let key = try? P384.Signing.PrivateKey(rawRepresentation: scalar.bytes) else {
                throw LoadError.unsupportedKey
            }
            return ECKey(privateX963: key.x963Representation, publicX963: key.publicKey.x963Representation)
        }
    }
}
