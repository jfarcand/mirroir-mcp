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
// ABOUTME: The JOSE pieces of ACME (RFC 8555 section 6.2): base64url, the account key's JWK and thumbprint (RFC 7638),
// ABOUTME: flattened ES256 JWS bodies, and the TLS-ALPN-01 key authorization with its acmeIdentifier digest (RFC 8737).

import CryptoKit
import Foundation

/// Signs ACME requests with the account key and derives what a challenge needs from it.
enum ACMEJWS {

    /// The signature algorithm of every request: ECDSA P-256 SHA-256, signature as raw `r || s`.
    static let algorithm = "ES256"
    /// The media type of a signed ACME request.
    static let contentType = "application/jose+json"

    /// Unpadded base64url (RFC 7515 section 2).
    static func base64url(_ bytes: some DataProtocol) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Decode unpadded base64url, or nil when `text` is not base64url.
    static func decodeBase64url(_ text: String) -> Data? {
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { standard += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: standard)
    }

    /// The JWK of a P-256 public key, members in the lexicographic order and
    /// without whitespace, as the thumbprint requires (RFC 7638 section 3.2).
    static func jwk(_ key: P256.Signing.PublicKey) -> String {
        let point = key.x963Representation
        // x963: 0x04 || X (32 bytes) || Y (32 bytes).
        let x = base64url(point.dropFirst().prefix(32))
        let y = base64url(point.dropFirst(33))
        return "{\"crv\":\"P-256\",\"kty\":\"EC\",\"x\":\"\(x)\",\"y\":\"\(y)\"}"
    }

    /// The account key's thumbprint: base64url of SHA-256 over its canonical JWK.
    static func thumbprint(_ key: P256.Signing.PublicKey) -> String {
        base64url(Array(SHA256.hash(data: Data(jwk(key).utf8))))
    }

    /// `token || '.' || thumbprint` (RFC 8555 section 8.1).
    static func keyAuthorization(token: String, accountKey: P256.Signing.PublicKey) -> String {
        token + "." + thumbprint(accountKey)
    }

    /// What the acmeIdentifier extension carries: SHA-256 of the key authorization (RFC 8737 section 3).
    static func acmeIdentifierDigest(keyAuthorization: String) -> [UInt8] {
        Array(SHA256.hash(data: Data(keyAuthorization.utf8)))
    }

    /// Who signs: the bare key for newAccount (and a lookup of the account), the account URL otherwise.
    enum Signer: Equatable {
        case jwk
        case kid(String)
    }

    /// The flattened JWS JSON body of one request (RFC 8555 section 6.2).
    ///
    /// - Parameter payload: The JSON to send, or empty for POST-as-GET.
    /// - Throws: when the key cannot sign.
    static func body(payload: Data, url: String, nonce: String, signer: Signer,
                     key: P256.Signing.PrivateKey) throws -> Data {
        let identity: String
        switch signer {
        case .jwk: identity = "\"jwk\":\(jwk(key.publicKey))"
        case .kid(let account): identity = "\"kid\":\(jsonString(account))"
        }
        let header = "{\"alg\":\"\(algorithm)\",\(identity),\"nonce\":\(jsonString(nonce)),\"url\":\(jsonString(url))}"
        let protected = base64url(Data(header.utf8))
        let encodedPayload = base64url(payload)
        let signature = try key.signature(for: Data((protected + "." + encodedPayload).utf8))
        let body = "{\"protected\":\"\(protected)\",\"payload\":\"\(encodedPayload)\","
            + "\"signature\":\"\(base64url(signature.rawRepresentation))\"}"
        return Data(body.utf8)
    }

    /// `text` as a JSON string literal.
    static func jsonString(_ text: String) -> String {
        var escaped = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            default:
                if scalar.value < 0x20 {
                    escaped += String(format: "\\u%04x", scalar.value)
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        return escaped + "\""
    }
}
