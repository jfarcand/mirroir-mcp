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
// ABOUTME: Tests for the OAuth primitives: PKCE S256, redirect URI rules, minted secrets and their hashes, and scope text.
// ABOUTME: Pure functions; RFC 7636 Appendix B gives the known-answer PKCE pair.

import XCTest
@testable import mirroir_mcp

final class OAuthPrimitivesTests: XCTestCase {

    // MARK: - PKCE

    func testTheRFC7636ExamplePairVerifies() {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let challenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        XCTAssertEqual(PKCE.challenge(for: verifier), challenge)
        XCTAssertTrue(PKCE.verify(verifier: verifier, challenge: challenge))
        XCTAssertFalse(PKCE.verify(verifier: verifier + "x", challenge: challenge))
        XCTAssertFalse(PKCE.verify(verifier: challenge, challenge: challenge), "plain is never accepted")
    }

    func testVerifierLengthAndAlphabet() {
        XCTAssertTrue(PKCE.isWellFormed(String(repeating: "a", count: 43)))
        XCTAssertTrue(PKCE.isWellFormed(String(repeating: "-._~", count: 32)))
        XCTAssertFalse(PKCE.isWellFormed(String(repeating: "a", count: 42)))
        XCTAssertFalse(PKCE.isWellFormed(String(repeating: "a", count: 129)))
        XCTAssertFalse(PKCE.isWellFormed(String(repeating: "a", count: 42) + "+"))
        XCTAssertFalse(PKCE.isWellFormed(String(repeating: "a", count: 42) + "é"))
        let short = String(repeating: "a", count: 42)
        XCTAssertFalse(PKCE.verify(verifier: short, challenge: PKCE.challenge(for: short)),
                       "a malformed verifier fails even when it hashes right")
        XCTAssertEqual(PKCE.method, "S256")
    }

    // MARK: - Redirect URIs

    func testRegistrationAcceptsHttpsAndLoopbackHttpOnly() {
        for uri in ["https://app.example.com/cb", "https://app.example.com/cb?x=1", "http://127.0.0.1/cb",
                    "http://localhost:8080/cb", "http://[::1]/cb"] {
            XCTAssertTrue(RedirectURIRules.isAcceptable(uri), uri)
        }
        for uri in ["http://app.example.com/cb", "https://app.example.com/cb#frag", "https://user@app.example.com/",
                    "https://*.example.com/cb", "https://app.example.com/a\\b", "https://app.example.com/a b",
                    "https://app.example.com/\u{7}", "javascript:alert(1)", "com.example.app:/cb", "/relative",
                    "https:///nohost"] {
            XCTAssertFalse(RedirectURIRules.isAcceptable(uri), uri)
        }
    }

    func testARedirectHostMustBeAValidCSPSource() {
        for uri in ["https://evil;sandbox/cb", "https://a'b/cb", "https://ev%3Bil/cb", "https://a_b.example/cb",
                    "https://a,b.example/cb", "https://[fe80::1%25en0]/cb"] {
            XCTAssertFalse(RedirectURIRules.isAcceptable(uri), uri)
        }
        for uri in ["https://xn--bcher-kva.de/cb", "http://[::1]:8080/cb", "https://192.0.2.1/cb"] {
            XCTAssertTrue(RedirectURIRules.isAcceptable(uri), uri)
        }
        XCTAssertEqual(RedirectURIRules.origin(of: "https://xn--bcher-kva.de/cb"), "https://xn--bcher-kva.de")
        XCTAssertEqual(RedirectURIRules.origin(of: "http://[::1]:8080/cb"), "http://[::1]:8080")
    }

    func testMatchingIsExactButForALoopbackPort() {
        XCTAssertTrue(RedirectURIRules.matches(requested: "https://app.example.com/cb",
                                               registered: "https://app.example.com/cb"))
        XCTAssertFalse(RedirectURIRules.matches(requested: "https://app.example.com/cb/",
                                                registered: "https://app.example.com/cb"))
        XCTAssertFalse(RedirectURIRules.matches(requested: "https://app.example.com:8443/cb",
                                                registered: "https://app.example.com/cb"),
                       "only a loopback port is free")
        XCTAssertTrue(RedirectURIRules.matches(requested: "http://127.0.0.1:53124/cb",
                                               registered: "http://127.0.0.1/cb"))
        XCTAssertTrue(RedirectURIRules.matches(requested: "http://localhost:9/cb",
                                               registered: "http://localhost:8080/cb"))
        XCTAssertFalse(RedirectURIRules.matches(requested: "http://localhost:9/cb",
                                                registered: "http://127.0.0.1/cb"), "the host is not free")
        XCTAssertFalse(RedirectURIRules.matches(requested: "http://127.0.0.1:9/other",
                                                registered: "http://127.0.0.1/cb"), "the path is not free")
        XCTAssertFalse(RedirectURIRules.matches(requested: "http://127.0.0.1:9/cb?x=1",
                                                registered: "http://127.0.0.1/cb"), "the query is not free")
    }

    func testOriginsAndHosts() {
        XCTAssertEqual(RedirectURIRules.origin(of: "https://App.Example.com/cb?x"), "https://app.example.com")
        XCTAssertEqual(RedirectURIRules.origin(of: "http://127.0.0.1:8080/cb"), "http://127.0.0.1:8080")
        XCTAssertEqual(RedirectURIRules.host(of: "https://App.Example.com/cb"), "app.example.com")
        XCTAssertTrue(RedirectURIRules.isLoopback("http://localhost:1/x"))
        XCTAssertFalse(RedirectURIRules.isLoopback("https://example.com/x"))
    }

    // MARK: - Secrets and scope

    func testMintedSecretsArePrefixedRandomAndHashedAsHex() {
        for kind in OAuthSecret.Kind.allCases {
            let value = OAuthSecret.generate(kind)
            XCTAssertTrue(value.hasPrefix(kind.rawValue))
            XCTAssertEqual(value.count, kind.rawValue.count + 43, "256 bits of base64url, unpadded")
            XCTAssertFalse(value.contains("+") || value.contains("/") || value.contains("="))
            XCTAssertNotEqual(value, OAuthSecret.generate(kind))
        }
        let hash = OAuthSecret.hash("abc")
        XCTAssertEqual(hash, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertTrue(OAuthSecret.matches(presented: "abc", storedHash: hash))
        XCTAssertFalse(OAuthSecret.matches(presented: "abd", storedHash: hash))
    }

    func testScopeParsingAndRendering() {
        XCTAssertEqual(OAuthScope.parse("mcp offline_access"), ["mcp", "offline_access"])
        XCTAssertNil(OAuthScope.parse(""))
        XCTAssertNil(OAuthScope.parse("mcp  viewer"), "an empty name between two spaces")
        XCTAssertNil(OAuthScope.parse("mc\"p"))
        XCTAssertEqual(OAuthScope.render(["viewer", "mcp"]), "mcp viewer")
    }

    func testOnlyOwnerMadeClientsMayUseClientCredentials() {
        let machine = OAuthClient.machine(named: "ci", now: Date()).client
        XCTAssertTrue(machine.mayUse(.clientCredentials))
        XCTAssertFalse(machine.mayUse(.authorizationCode))
        XCTAssertTrue(machine.isConfidential)
        XCTAssertTrue(machine.clientID.hasPrefix(OAuthClient.machineClientPrefix))
        let selfRegistered = OAuthClient(
            clientID: "c", name: "c", registration: .dynamic, authMethod: .clientSecretBasic, secretHash: "x",
            grantTypes: [.clientCredentials, .authorizationCode], redirectURIs: [], createdAt: Date())
        XCTAssertFalse(selfRegistered.mayUse(.clientCredentials), "a self-registered client never gets it")
        XCTAssertTrue(selfRegistered.mayUse(.authorizationCode))
    }
}
