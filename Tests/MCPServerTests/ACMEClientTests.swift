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
// ABOUTME: Tests for the ACME wire client against a scripted transport: nonce handling and the badNonce retry, the
// ABOUTME: terms of service and external-account refusals, problem documents, and Retry-After bounds.

import CryptoKit
import XCTest
@testable import mirroir_mcp

/// An ACME authority played by a closure, recording each request. A stand-in for the network:
/// the refusals it plays (badNonce, terms, external accounts) are hard to provoke on a real
/// authority on demand; the real exchange runs against Pebble in ACMEPebbleIssuanceTests.
final class ScriptedACMETransport: ACMEHTTPTransporting, @unchecked Sendable {
    // @unchecked Sendable: `log` is guarded by `lock`.
    struct Request {
        let url: String
        let body: Data?
    }

    private let lock = NSLock()
    private var log: [Request] = []
    private let answer: @Sendable (String, Data?, Int) throws -> ACMEHTTPResponse

    /// - Parameter answer: Given the URL, the body and how many requests came before, the response.
    init(answer: @escaping @Sendable (String, Data?, Int) throws -> ACMEHTTPResponse) {
        self.answer = answer
    }

    var requests: [Request] { lock.withLock { log } }

    func send(url: URL, body: Data?) throws -> ACMEHTTPResponse {
        let index = lock.withLock { () -> Int in
            log.append(Request(url: url.absoluteString, body: body))
            return log.count - 1
        }
        return try answer(url.absoluteString, body, index)
    }

    static let base = "https://acme.test"

    static func directory(terms: String? = nil, external: Bool = false, renewalInfo: Bool = false) -> Data {
        var meta: [String: Any] = ["externalAccountRequired": external]
        if let terms { meta["termsOfService"] = terms }
        var directory: [String: Any] = ["newNonce": base + "/nonce", "newAccount": base + "/acct",
                                        "newOrder": base + "/order", "meta": meta]
        if renewalInfo { directory["renewalInfo"] = base + "/ari" }
        return (try? JSONSerialization.data(withJSONObject: directory)) ?? Data()
    }

    static func response(_ status: Int, _ body: Data = Data(), headers: [String: String] = [:]) -> ACMEHTTPResponse {
        ACMEHTTPResponse(status: status, headers: headers.reduce(into: [:]) { $0[$1.key.lowercased()] = [$1.value] },
                         body: body)
    }

    static func problem(_ type: String, status: Int, nonce: String) -> ACMEHTTPResponse {
        response(status, Data("{\"type\":\"urn:ietf:params:acme:error:\(type)\",\"detail\":\"scripted\"}".utf8),
                 headers: ["Replay-Nonce": nonce])
    }
}

final class ACMEClientTests: XCTestCase {

    private typealias Script = ScriptedACMETransport

    private func client(_ transport: Script) throws -> ACMEClient {
        ACMEClient(directoryURL: try XCTUnwrap(URL(string: Script.base + "/dir")),
                   accountKey: P256.Signing.PrivateKey(), transport: transport, sleep: { _ in })
    }

    /// The nonce a signed body carries.
    private func nonce(of body: Data?) throws -> String? {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(body)) as? [String: String])
        let header = try XCTUnwrap(ACMEJWS.decodeBase64url(try XCTUnwrap(object["protected"])))
        return (try JSONSerialization.jsonObject(with: header) as? [String: Any])?["nonce"] as? String
    }

    func testABadNonceIsRetriedWithTheFreshNonce() throws {
        let transport = Script { url, _, index in
            switch url {
            case Script.base + "/dir": return Script.response(200, Script.directory())
            case Script.base + "/nonce": return Script.response(204, headers: ["Replay-Nonce": "first"])
            case Script.base + "/acct" where index == 2: return Script.problem("badNonce", status: 400, nonce: "second")
            case Script.base + "/acct":
                return Script.response(201, Data("{}".utf8), headers: ["Location": Script.base + "/acct/1",
                                                                       "Replay-Nonce": "third"])
            default: return Script.response(404)
            }
        }
        let account = try client(transport).account(agreeToTerms: false, contact: nil)
        XCTAssertEqual(account, Script.base + "/acct/1")
        let posts = transport.requests.filter { $0.url == Script.base + "/acct" }
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(try nonce(of: posts[0].body), "first")
        XCTAssertEqual(try nonce(of: posts[1].body), "second", "the refusal's own nonce signs the retry")
    }

    func testTermsAreNeverAgreedOnTheUsersBehalf() throws {
        let transport = Script { url, _, _ in
            url.hasSuffix("/dir") ? Script.response(200, Script.directory(terms: "https://acme.test/terms"))
                : Script.response(500)
        }
        XCTAssertThrowsError(try client(transport).account(agreeToTerms: false, contact: nil)) { error in
            XCTAssertEqual(error as? ACMEError, .termsNotAgreed("https://acme.test/terms"))
            XCTAssertTrue(error.localizedDescription.contains("--acme-agree-tos"))
        }
        XCTAssertEqual(transport.requests.count, 1, "nothing is sent to create the account")
    }

    func testAnAuthorityRequiringAnExternalAccountIsRefused() throws {
        let transport = Script { _, _, _ in Script.response(200, Script.directory(external: true)) }
        XCTAssertThrowsError(try client(transport).account(agreeToTerms: true, contact: nil)) { error in
            XCTAssertEqual(error as? ACMEError, .externalAccountRequired)
        }
    }

    func testTheAgreementAndTheContactAreSent() throws {
        let transport = Script { url, _, _ in
            switch url {
            case Script.base + "/dir": return Script.response(200, Script.directory(terms: "https://acme.test/terms"))
            case Script.base + "/nonce": return Script.response(204, headers: ["Replay-Nonce": "n"])
            default: return Script.response(201, Data("{}".utf8), headers: ["Location": Script.base + "/acct/9"])
            }
        }
        try client(transport).account(agreeToTerms: true, contact: "owner@example.com")
        let post = try XCTUnwrap(transport.requests.last?.body)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: post) as? [String: String])
        let payload = try XCTUnwrap(ACMEJWS.decodeBase64url(try XCTUnwrap(object["payload"])))
        let request = try XCTUnwrap(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertEqual(request["termsOfServiceAgreed"] as? Bool, true)
        XCTAssertEqual(request["contact"] as? [String], ["mailto:owner@example.com"])
    }

    func testAProblemDocumentBecomesTheError() throws {
        let transport = Script { url, _, _ in
            switch url {
            case Script.base + "/dir": return Script.response(200, Script.directory())
            case Script.base + "/nonce": return Script.response(204, headers: ["Replay-Nonce": "n"])
            default: return Script.problem("rateLimited", status: 429, nonce: "m")
            }
        }
        XCTAssertThrowsError(try client(transport).account(agreeToTerms: false, contact: nil)) { error in
            guard case .problem(let problem, let status)? = error as? ACMEError else {
                return XCTFail("not a problem: \(error)")
            }
            XCTAssertEqual(problem.shortType, "rateLimited")
            XCTAssertEqual(status, 429)
            XCTAssertFalse((error as? ACMEError)?.isFailedValidation ?? true)
        }
    }

    func testNoRenewalInformationWithoutARIInTheDirectory() throws {
        let transport = Script { _, _, _ in Script.response(200, Script.directory()) }
        XCTAssertNil(try client(transport).renewalInfo(certificateID: "a.b"))
    }

    func testRetryAfterIsBounded() {
        XCTAssertEqual(ACMEClient.retryAfter(nil), ACMEClient.defaultPollInterval)
        XCTAssertEqual(ACMEClient.retryAfter("0"), 1)
        XCTAssertEqual(ACMEClient.retryAfter("5"), 5)
        XCTAssertEqual(ACMEClient.retryAfter("86400"), ACMEClient.maxPollInterval)
        XCTAssertEqual(ACMEClient.retryAfter("Wed, 21 Oct 2026 07:28:00 GMT"), ACMEClient.defaultPollInterval)
    }
}
