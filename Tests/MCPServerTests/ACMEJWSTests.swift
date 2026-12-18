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
// ABOUTME: Tests for ACME's JOSE pieces: base64url, the canonical JWK and its thumbprint (RFC 7517 A.1 key), the key
// ABOUTME: authorization and acmeIdentifier digest, and ES256 JWS bodies whose signatures CryptoKit verifies.

import CryptoKit
import XCTest
@testable import mirroir_mcp

final class ACMEJWSTests: XCTestCase {

    /// The P-256 public key of RFC 7517 appendix A.1.
    private func rfc7517Key() throws -> P256.Signing.PublicKey {
        let x = try XCTUnwrap(ACMEJWS.decodeBase64url("MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4"))
        let y = try XCTUnwrap(ACMEJWS.decodeBase64url("4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM"))
        return try P256.Signing.PublicKey(x963Representation: Data([0x04]) + x + y)
    }

    /// The tls-alpn-01 token of RFC 8737 section 3's example challenge.
    private let token = "evaGxfADs6pSRb2LAv9IZf17Dt3juxGJ-PCt92wr-oA"

    func testBase64urlHasNoPaddingAndTheURLAlphabet() throws {
        XCTAssertEqual(ACMEJWS.base64url([0xFB, 0xFF]), "-_8")
        XCTAssertEqual(ACMEJWS.base64url(Data()), "")
        XCTAssertEqual(ACMEJWS.decodeBase64url("-_8"), Data([0xFB, 0xFF]))
        XCTAssertNil(ACMEJWS.decodeBase64url("a"))
    }

    func testTheJWKIsCanonicalAndItsThumbprintMatchesOpenSSL() throws {
        let key = try rfc7517Key()
        XCTAssertEqual(ACMEJWS.jwk(key), "{\"crv\":\"P-256\",\"kty\":\"EC\","
            + "\"x\":\"MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4\",\"y\":\"4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM\"}")
        // Computed independently: printf '%s' '<that JWK>' | openssl dgst -sha256 -binary | base64url.
        XCTAssertEqual(ACMEJWS.thumbprint(key), "cn-I_WNMClehiVp51i_0VpOENW1upEerA8sEam5hn-s")
    }

    func testTheKeyAuthorizationAndItsAcmeIdentifierDigest() throws {
        let key = try rfc7517Key()
        let keyAuthorization = ACMEJWS.keyAuthorization(token: token, accountKey: key)
        XCTAssertEqual(keyAuthorization, token + ".cn-I_WNMClehiVp51i_0VpOENW1upEerA8sEam5hn-s")
        // printf '%s' '<key authorization>' | openssl dgst -sha256
        let digest = ACMEJWS.acmeIdentifierDigest(keyAuthorization: keyAuthorization)
        XCTAssertEqual(digest.map { String(format: "%02x", $0) }.joined(),
                       "d5f092d6587a58bb8159bbe499d121772984bd347c32e23add7aa545595e33d4")
        XCTAssertEqual(digest.count, 32)
    }

    private struct Decoded {
        let header: [String: Any]
        let payload: Data
        let signingInput: Data
        let signature: Data
    }

    private func decode(_ body: Data) throws -> Decoded {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: String])
        let protected = try XCTUnwrap(object["protected"])
        let payload = try XCTUnwrap(object["payload"])
        let header = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: try XCTUnwrap(ACMEJWS.decodeBase64url(protected))) as? [String: Any])
        return Decoded(header: header, payload: try XCTUnwrap(ACMEJWS.decodeBase64url(payload)),
                       signingInput: Data((protected + "." + payload).utf8),
                       signature: try XCTUnwrap(ACMEJWS.decodeBase64url(try XCTUnwrap(object["signature"]))))
    }

    func testANewAccountRequestCarriesTheJWKAndVerifies() throws {
        let key = P256.Signing.PrivateKey()
        let payload = Data("{\"termsOfServiceAgreed\":true}".utf8)
        let body = try ACMEJWS.body(payload: payload, url: "https://acme.test/new-acct", nonce: "n0nce",
                                    signer: .jwk, key: key)
        let decoded = try decode(body)
        XCTAssertEqual(decoded.header["alg"] as? String, "ES256")
        XCTAssertEqual(decoded.header["nonce"] as? String, "n0nce")
        XCTAssertEqual(decoded.header["url"] as? String, "https://acme.test/new-acct")
        XCTAssertNil(decoded.header["kid"])
        let jwk = try XCTUnwrap(decoded.header["jwk"] as? [String: String])
        XCTAssertEqual(jwk["crv"], "P-256")
        XCTAssertEqual(decoded.payload, payload)
        // ES256 is the raw r || s, 64 bytes, which CryptoKit verifies against the account key.
        XCTAssertEqual(decoded.signature.count, 64)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: decoded.signature)
        XCTAssertTrue(key.publicKey.isValidSignature(signature, for: decoded.signingInput))
        XCTAssertFalse(P256.Signing.PrivateKey().publicKey.isValidSignature(signature, for: decoded.signingInput))
    }

    /// The account key lives in the Secure Enclave: its ES256 signature must verify like a software key's.
    /// A Mac without one (CI's virtual Macs) signs with a software key through the same protocol instead.
    func testARequestSignedInTheSecureEnclaveVerifiesAgainstItsJWK() throws {
        let key: any ACMEAccountKey = SecureEnclave.isAvailable ? try SecureEnclaveKey.make() : P256.Signing.PrivateKey()
        let body = try ACMEJWS.body(payload: Data("{}".utf8), url: "https://acme.test/new-acct", nonce: "n",
                                    signer: .jwk, key: key)
        let decoded = try decode(body)
        let jwk = try XCTUnwrap(decoded.header["jwk"] as? [String: String])
        let point = Data([0x04]) + (try XCTUnwrap(ACMEJWS.decodeBase64url(try XCTUnwrap(jwk["x"]))))
            + (try XCTUnwrap(ACMEJWS.decodeBase64url(try XCTUnwrap(jwk["y"]))))
        let announced = try P256.Signing.PublicKey(x963Representation: point)
        XCTAssertEqual(announced.x963Representation, key.publicKey.x963Representation)
        XCTAssertEqual(decoded.signature.count, 64)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: decoded.signature)
        XCTAssertTrue(announced.isValidSignature(signature, for: decoded.signingInput))
        XCTAssertFalse(announced.isValidSignature(signature, for: Data("another input".utf8)))
    }

    func testALaterRequestIsSignedByAccountURLAndPostAsGetHasAnEmptyPayload() throws {
        let key = P256.Signing.PrivateKey()
        let body = try ACMEJWS.body(payload: Data(), url: "https://acme.test/order/1", nonce: "abc",
                                    signer: .kid("https://acme.test/acct/7"), key: key)
        let decoded = try decode(body)
        XCTAssertEqual(decoded.header["kid"] as? String, "https://acme.test/acct/7")
        XCTAssertNil(decoded.header["jwk"])
        XCTAssertTrue(decoded.payload.isEmpty)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: decoded.signature)
        XCTAssertTrue(key.publicKey.isValidSignature(signature, for: decoded.signingInput))
    }

    func testJSONStringsAreEscaped() {
        XCTAssertEqual(ACMEJWS.jsonString("a\"b\\c\n\u{1}"), "\"a\\\"b\\\\c\\n\\u0001\"")
    }
}
