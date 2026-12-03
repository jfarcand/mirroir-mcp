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
// ABOUTME: Tests for GET and POST /oauth/authorize: the check order, error page versus redirect, iss, the owner key and CSP.
// ABOUTME: Drives the real LocalAuthorizationServer over a temporary state directory.

import XCTest
@testable import mirroir_mcp

final class OAuthAuthorizeEndpointTests: XCTestCase {

    private var fixture: OAuthTestServer!

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
    }

    override func tearDown() {
        fixture = nil
    }

    private func authorize(_ overrides: [String: String?] = [:]) -> HTTPResponse {
        fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters(overrides))
    }

    private func page(_ response: HTTPResponse) -> String {
        String(decoding: response.body, as: UTF8.self)
    }

    // MARK: - GET

    func testAValidRequestShowsTheConsentFormWithTheRedirectHost() {
        let response = authorize()
        XCTAssertEqual(response.status, 200)
        let html = page(response)
        XCTAssertTrue(html.contains("app.example.com"), "the redirect host is shown")
        XCTAssertTrue(html.contains("Example App"))
        XCTAssertTrue(html.contains("https://phone.example.com/mcp"))
        XCTAssertTrue(html.contains("name=\"owner_key\""))
        XCTAssertTrue(html.contains("autocomplete=\"current-password\""))
        XCTAssertTrue(html.contains("name=\"state\" value=\"st4te\""), "the request rides the form")
        XCTAssertFalse(html.contains("<script"))
        XCTAssertEqual(response.headers["Cache-Control"], "no-store")
        XCTAssertEqual(response.headers["X-Frame-Options"], "DENY")
        let csp = response.headers["Content-Security-Policy"] ?? ""
        XCTAssertTrue(csp.contains("form-action 'self' https://app.example.com;"), csp)
        XCTAssertTrue(csp.contains("frame-ancestors 'none'"), csp)
        XCTAssertTrue(csp.hasPrefix("default-src 'none'"), csp)
    }

    func testAnUnknownClientOrUnregisteredRedirectGetsAPageNeverARedirect() {
        for overrides: [String: String?] in [
            ["client_id": nil], ["client_id": "mirroir-dcr-unknown"], ["client_id": "http://evil.example/client.json"],
            ["client_id": "https://evil.example:8443/client.json"], ["client_id": "https://evil.example/"],
            ["redirect_uri": nil], ["redirect_uri": "https://evil.example/cb"],
            ["redirect_uri": "https://app.example.com/callback/x"],
        ] {
            let response = authorize(overrides)
            XCTAssertEqual(response.status, 400, "\(overrides)")
            XCTAssertNil(response.headers["Location"], "\(overrides)")
            XCTAssertEqual(response.headers["Content-Type"], "text/html; charset=utf-8")
        }
    }

    func testAMachineClientCannotAskForAuthorization() throws {
        let machine = try fixture.addMachineClient()
        let response = authorize(["client_id": machine.id])
        XCTAssertEqual(response.status, 400)
        XCTAssertNil(response.headers["Location"])
    }

    func testErrorsAfterTheRedirectIsVerifiedGoBackWithIssAndState() throws {
        let cases: [([String: String?], String)] = [
            (["response_type": "token"], "unsupported_response_type"),
            (["resource": "https://other.example.com/mcp"], "invalid_target"),
            (["resource": "not a url"], "invalid_target"),
            (["scope": "admin"], "invalid_scope"),
            (["scope": "viewer"], "invalid_scope"),
            (["code_challenge": nil], "invalid_request"),
            (["code_challenge": "short"], "invalid_request"),
            (["code_challenge_method": nil], "invalid_request"),
            (["code_challenge_method": "plain"], "invalid_request"),
        ]
        for (overrides, error) in cases {
            let response = authorize(overrides)
            XCTAssertEqual(response.status, 302, "\(overrides)")
            let parameters = try OAuthTestServer.redirectParameters(response)
            XCTAssertEqual(parameters["error"], error, "\(overrides)")
            XCTAssertEqual(parameters["state"], "st4te")
            XCTAssertEqual(parameters["iss"], OAuthTestServer.issuer)
            XCTAssertTrue(response.headers["Location"]?.hasPrefix(OAuthTestServer.redirectURI + "?") ?? false)
        }
    }

    func testAControlCharacterOrOverlongStateIsRefusedWithoutEchoingIt() throws {
        for state in ["a\u{1}b", String(repeating: "s", count: 1_025)] {
            let response = authorize(["state": state])
            let parameters = try OAuthTestServer.redirectParameters(response)
            XCTAssertEqual(parameters["error"], "invalid_request")
            XCTAssertNil(parameters["state"])
            XCTAssertEqual(parameters["iss"], OAuthTestServer.issuer)
        }
    }

    func testTheResourceAndScopeDefaultToTheFirstResource() {
        let response = authorize(["resource": nil, "scope": nil])
        XCTAssertEqual(response.status, 200)
        XCTAssertTrue(page(response).contains("https://phone.example.com/mcp"))
        XCTAssertTrue(page(response).contains("<dd>mcp</dd>"))
    }

    func testTheOtherResourceIsAuthorizedWithItsOwnScope() {
        let response = authorize(["resource": "https://PHONE.example.com:443/rfb/", "scope": "viewer"])
        XCTAssertEqual(response.status, 200, "the resource is compared in canonical form")
        XCTAssertTrue(page(response).contains("https://phone.example.com/rfb"))
    }

    func testALoopbackOnlyClientIsFlagged() throws {
        try fixture.context.clients.add(OAuthTestServer.publicClient(id: "cli", redirects: ["http://127.0.0.1/cb"]))
        let response = authorize(["client_id": "cli", "redirect_uri": "http://127.0.0.1:61000/cb"])
        XCTAssertEqual(response.status, 200)
        XCTAssertTrue(page(response).contains("class=\"warn\""))
        XCTAssertFalse(page(authorize()).contains("class=\"warn\""), "a client with a web redirect is not")
    }

    func testReflectedValuesAreEscaped() {
        let response = authorize(["state": "<script>alert(1)</script>\""])
        XCTAssertFalse(page(response).contains("<script>alert"))
        XCTAssertTrue(page(response).contains("&lt;script&gt;alert(1)&lt;/script&gt;&quot;"))
    }

    func testOtherMethodsAreRefused() {
        let response = fixture.server.respond(
            to: HTTPRequest(method: "PUT", path: OAuthMetadata.authorizePath, headers: [:], body: Data()),
            peer: OAuthTestServer.peer)
        XCTAssertEqual(response.status, 405)
        XCTAssertEqual(response.headers["Allow"], "GET, POST")
    }

    // MARK: - POST

    func testTheRightKeyAnswersACodeWithStateAndIss() throws {
        let response = fixture.approve()
        XCTAssertEqual(response.status, 303)
        let parameters = try OAuthTestServer.redirectParameters(response)
        XCTAssertTrue(parameters["code"]?.hasPrefix(OAuthSecret.Kind.authorizationCode.rawValue) ?? false)
        XCTAssertEqual(parameters["state"], "st4te")
        XCTAssertEqual(parameters["iss"], OAuthTestServer.issuer)
        XCTAssertEqual(response.headers["Cache-Control"], "no-store")
    }

    func testTheKeyIsAcceptedHoweverItIsTyped() throws {
        let typed = fixture.ownerKey.lowercased().replacingOccurrences(of: "-", with: " ")
        XCTAssertEqual(fixture.approve(key: typed).status, 303)
    }

    func testAWrongKeyShowsTheFormAgainWithoutACode() {
        let response = fixture.approve(key: "WRONG-KEY")
        XCTAssertEqual(response.status, 403)
        XCTAssertNil(response.headers["Location"])
        XCTAssertTrue(page(response).contains("That key is not right."))
        XCTAssertFalse(page(response).contains(fixture.ownerKey))
    }

    func testDenyGoesBackAsAccessDeniedWithoutAKey() throws {
        let response = fixture.approve(key: "", action: "deny")
        XCTAssertEqual(response.status, 303)
        let parameters = try OAuthTestServer.redirectParameters(response)
        XCTAssertEqual(parameters["error"], "access_denied")
        XCTAssertEqual(parameters["iss"], OAuthTestServer.issuer)
        XCTAssertNil(parameters["code"])
    }

    func testThePostMustComeFromTheIssuersOwnPage() {
        var fields = OAuthTestServer.authorizeParameters()
        fields[OwnerKeyAuthenticator.fieldName] = fixture.ownerKey
        fields[OAuthPages.actionField] = OAuthPages.approveAction
        for origin in [nil, "null", "https://evil.example", "http://phone.example.com"] {
            let response = fixture.post(OAuthMetadata.authorizePath, fields, origin: origin)
            XCTAssertEqual(response.status, 403, origin ?? "no origin")
            XCTAssertNil(response.headers["Location"])
        }
    }

    func testThePostReRunsEveryCheck() {
        let tampered = fixture.approve(["redirect_uri": "https://evil.example/cb"])
        XCTAssertEqual(tampered.status, 400)
        XCTAssertNil(tampered.headers["Location"])
        let notForm = fixture.server.respond(to: HTTPRequest(
            method: "POST", path: OAuthMetadata.authorizePath,
            headers: ["origin": OAuthTestServer.issuer, "content-type": "application/json"], body: Data("{}".utf8)),
            peer: OAuthTestServer.peer)
        XCTAssertEqual(notForm.status, 400)
        XCTAssertEqual(fixture.approve(action: "maybe").status, 400)
    }

    func testRepeatedWrongKeysAre429WithRetryAfter() throws {
        fixture = try OAuthTestServer(throttle: {
            AuthThrottle(baseDelay: 30, maxDelay: 30, maxPending: 1, now: { 1_000 })
        })
        XCTAssertEqual(fixture.approve(key: "WRONG").status, 403)
        let throttled = fixture.approve()
        XCTAssertEqual(throttled.status, 429)
        XCTAssertEqual(throttled.headers["Retry-After"], "30")
        XCTAssertNil(throttled.headers["Location"])
    }

    func testNoOwnerKeyMeansNoApproval() throws {
        try FileManager.default.removeItem(atPath: OwnerKey.path(in: fixture.directory))
        let response = fixture.approve()
        XCTAssertEqual(response.status, 503)
        XCTAssertTrue(page(response).contains("auth owner-key"))
    }

    func testARedirectWithAQueryKeepsIt() throws {
        try fixture.context.clients.add(OAuthTestServer.publicClient(id: "q", redirects: ["https://q.example/cb?a=1"]))
        let response = fixture.approve(["client_id": "q", "redirect_uri": "https://q.example/cb?a=1"])
        let location = try XCTUnwrap(response.headers["Location"])
        XCTAssertTrue(location.hasPrefix("https://q.example/cb?a=1&code="), location)
    }
}
