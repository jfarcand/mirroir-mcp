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
// ABOUTME: The pure parts of a pairing: reading Retry-After by its bytes, the sign-in address check, the two 200 bodies and the Mac's name.
// ABOUTME: The vectors are written here from the rules; the relay's own vectors are in RelayPairingFixtureTests.

import Foundation
import XCTest
@testable import mirroir_mcp

final class RelayPairingWaitTests: XCTestCase {

    func testRetryAfterIsReadByItsBytes() {
        for text in ["+30", " 30", "30 ", "3 0", "0x1e", "٣٠", "", "-0", "30s", "1e2", "30,30", "３０"] {
            XCTAssertEqual(RelayPairingWait.read(text), .notDelaySeconds, "'\(text)'")
        }
        XCTAssertEqual(RelayPairingWait.read(nil), RetryAfterReading.none)
        XCTAssertEqual(RelayPairingWait.read("0"), .seconds(0))
        XCTAssertEqual(RelayPairingWait.read("007"), .seconds(7))
        XCTAssertEqual(RelayPairingWait.read("0000030"), .seconds(30))
        XCTAssertEqual(RelayPairingWait.read("600"), .seconds(600))
        XCTAssertEqual(RelayPairingWait.read("601"), .aboveCap)
        XCTAssertEqual(RelayPairingWait.read(String(repeating: "9", count: 400)), .aboveCap)
    }

    func testTheLogFormComesFromTheSameReading() {
        let readings: [(RetryAfterReading, seconds: Int, log: String)] = [
            (.none, 0, "none"), (.seconds(0), 0, "0 s"), (.seconds(45), 45, "45 s"),
            (.aboveCap, 600, "above 600 s (counted as 600)"), (.notDelaySeconds, 0, "not delay-seconds (counted as 0)"),
        ]
        for (reading, seconds, log) in readings {
            XCTAssertEqual(reading.seconds, seconds, log)
            XCTAssertEqual(reading.logForm, log)
            XCTAssertEqual(RelayPairingWait.afterRefusal(reading, interval: 5), max(10, seconds), log)
        }
        XCTAssertEqual(RelayPairingWait.afterNoAnswer(interval: 15), 30)
    }
}

final class RelayVerificationURITests: XCTestCase {

    private let host = "tunnel.relay.example"
    private let code = "WDJB-MJHT"

    func testTheRelaysOwnPageIsAccepted() {
        for uri in ["https://tunnel.relay.example/pair", "https://tunnel.relay.example", "https://tunnel.relay.example/",
                    "https://tunnel.relay.example/a/b-c_d"] {
            XCTAssertTrue(RelayVerificationURI.check(uri, dialledHost: host, userCode: code), uri)
        }
    }

    func testEveryOtherShapeIsRefused() {
        let refused = [
            "http://tunnel.relay.example/pair", "HTTPS://tunnel.relay.example/pair", "https:/tunnel.relay.example/pair",
            "https://evil.example/pair", "https://tunnel.relay.example.evil.example/pair",
            "https://relay.example/pair", "https://Tunnel.relay.example/pair",
            "https://user@tunnel.relay.example/pair", "https://tunnel.relay.example@evil.example/pair",
            "https://tunnel.relay.example:443/pair", "https://tunnel.relay.example:8443/pair",
            "https://tunnel.relay.example/pair#top", "https://tunnel.relay.example#top",
            "https://tunnel.relay.example/pair?next=1", "https://tunnel.relay.example?x",
            "https://tunnel.relay.example/pair/WDJB-MJHT", "https://tunnel.relay.example/pair/WDJBMJHT",
            "https://tunnel.relay.example/pair/wdjb-mjht", "https://tunnel.relay.example/pair/wdjbmjht",
            "https://tunnel.relay.example\\@evil.example/pair", "https://tunnel.relay.example/pair\\x",
            "https://tunnel.relay.example/pa ir", "https://tunnel.relay.example/pair\u{07}",
            "https://tunnel.relay.example/pair\n", "https://tunnel.relay.example./pair",
            "https://tunnel.relay.example/é", "https://tunnel.relay.example/" + String(repeating: "a", count: 230),
            "https://", "",
        ]
        for uri in refused {
            XCTAssertFalse(RelayVerificationURI.check(uri, dialledHost: host, userCode: code), uri)
        }
        XCTAssertEqual(("https://tunnel.relay.example/" + String(repeating: "a", count: 230)).utf8.count, 259)
        let longest = "https://tunnel.relay.example/" + String(repeating: "a", count: 226)
        XCTAssertEqual(longest.utf8.count, RelayVerificationURI.maxLength)
        XCTAssertTrue(RelayVerificationURI.check(longest, dialledHost: host, userCode: code))
        XCTAssertFalse(RelayVerificationURI.check(longest + "a", dialledHost: host, userCode: code))
        XCTAssertFalse(RelayVerificationURI.check("https:///pair", dialledHost: "", userCode: code))
    }
}

final class RelayPairingResponseTests: XCTestCase {

    private let host = TestRelay.hostname

    private func grant(_ json: String) -> Result<RelayPairingGrant, RelayPairingResponse.GrantError> {
        RelayPairingResponse.grant(body: Data(json.utf8), dialledHost: host)
    }

    private func grantJSON(expiresIn: String = "600", interval: String? = "5", extra: String = "") -> String {
        let intervalMember = interval.map { #","interval":\#($0)"# } ?? ""
        return #"{"device_code":"dc","user_code":"WDJB-MJHT","verification_uri":"https://\#(host)/pair","#
            + #""expires_in":\#(expiresIn)\#(intervalMember)\#(extra)}"#
    }

    func testAGrantIsReadAndBroughtInsideWhatAPairingCanHave() throws {
        let plain = try grant(grantJSON()).get()
        XCTAssertEqual(plain.userCode, "WDJB-MJHT")
        XCTAssertEqual(plain.deviceCode.reveal(), Array("dc".utf8))
        XCTAssertEqual(plain.verificationURI, "https://\(host)/pair")
        XCTAssertEqual([plain.lifetime, plain.interval], [600, 5])
        XCTAssertEqual(try grant(grantJSON(interval: nil)).get().interval, 5, "an absent interval is 5 seconds")
        XCTAssertEqual(try grant(grantJSON(interval: "1")).get().interval, 5)
        XCTAssertEqual(try grant(grantJSON(interval: "3600")).get().interval, 60)
        XCTAssertEqual(try grant(grantJSON(expiresIn: "86400")).get().lifetime, 600)
        XCTAssertEqual(try grant(grantJSON(expiresIn: "90")).get().lifetime, 90)
        let complete = #","verification_uri_complete":"https://evil.example/?c=WDJB-MJHT""#
        XCTAssertEqual(try grant(grantJSON(extra: complete)).get(), plain, "a link that carries the code is not read")
    }

    func testNumbersThatAreNotIntegersAreRefused() throws {
        for number in ["true", "\"5\"", "5.5", "999999999999999999999999999999", "null", "[5]", "0", "-5"] {
            XCTAssertEqual(grant(grantJSON(expiresIn: number)), .failure(.malformed), "expires_in \(number)")
        }
        for number in ["true", "\"5\"", "5.5", "999999999999999999999999999999"] {
            XCTAssertEqual(grant(grantJSON(interval: number)), .failure(.malformed), "interval \(number)")
        }
        for number in ["0", "-5", "4"] {
            XCTAssertEqual(try grant(grantJSON(interval: number)).get().interval, 5, "interval \(number)")
        }
        // A whole number written with a fraction part is the integer it equals.
        XCTAssertEqual(try grant(grantJSON(expiresIn: "300.0", interval: "5.0")).get().lifetime, 300)
    }

    func testAGrantWithAMissingOrUnprintableMemberIsRefused() {
        let uri = "https://\(host)/pair"
        let bodies = [
            "", "[]", "not json", #"{"error":"invalid_request"}"#,
            PairingAnswers.json(["user_code": "WDJB-MJHT", "verification_uri": uri, "expires_in": 600]),
            PairingAnswers.grantBody(deviceCode: "", userCode: "WDJB-MJHT"),
            PairingAnswers.grantBody(deviceCode: "d c", userCode: "WDJB-MJHT"),
            PairingAnswers.grantBody(deviceCode: "dc", userCode: ""),
            PairingAnswers.grantBody(deviceCode: "dc", userCode: "WDJB\u{1b}[2J"),
            PairingAnswers.grantBody(deviceCode: "dc", userCode: String(repeating: "B", count: 33)),
            PairingAnswers.grantBody(deviceCode: String(repeating: "d", count: 256), userCode: "WDJB-MJHT"),
        ]
        for body in bodies { XCTAssertEqual(grant(body), .failure(.malformed), body) }
        XCTAssertEqual(grant(PairingAnswers.grantBody(deviceCode: "dc", userCode: "WDJB-MJHT",
                                                      uri: "https://evil.example/pair")),
                       .failure(.verificationURIRefused))
    }

    func testAnApprovalIsRead() throws {
        let body = PairingAnswers.approvalBody(token: "mre1_abc", expiresIn: 9_000, provider: "github", name: "octocat")
        let approval = try RelayPairingResponse.approval(body: Data(body.utf8), dialledHost: host).get()
        XCTAssertEqual(approval.enrolmentToken.reveal(), Array("mre1_abc".utf8))
        XCTAssertEqual(approval.tokenLifetime, 600)
        XCTAssertEqual([approval.accountProvider, approval.accountName], ["github", "octocat"])
        let unreadable = [
            "", "{}", PairingAnswers.approvalBody(token: ""), PairingAnswers.approvalBody(token: "a b"),
            PairingAnswers.approvalBody(token: String(repeating: "t", count: RelayTunnelLimits.maxToken + 1)),
            PairingAnswers.approvalBody(token: "t", expiresIn: 0),
            PairingAnswers.json(["enrolment_token": "t", "expires_in": 600, "relay_hostname": host]),
        ]
        for body in unreadable {
            XCTAssertEqual(RelayPairingResponse.approval(body: Data(body.utf8), dialledHost: host),
                           .failure(.malformed), body)
        }
    }

    func testAnApprovalForAnotherHostIsNoApproval() {
        for other in ["evil.example", "Tunnel.relay.example", "tunnel.relay.example.", ""] {
            let body = PairingAnswers.approvalBody(token: "mre1_abc", host: other)
            let result = RelayPairingResponse.approval(body: Data(body.utf8), dialledHost: host)
            XCTAssertEqual(result, .failure(.anotherHost), other)
            guard case .failure(let error) = result, !other.isEmpty else { continue }
            XCTAssertFalse(String(reflecting: error).contains(other), "the error holds the relay's text")
        }
    }

    func testAnErrorCodeIsAMemberOfAClosedSet() {
        XCTAssertEqual(RelayPairingResponse.errorCode(body: Data(#"{"error":"slow_down","error_description":"x"}"#.utf8)),
                       .slowDown)
        for body in [#"{"error":"something_else"}"#, #"{"error":"other"}"#, #"{"error":"none"}"#, #"{"error":""}"#] {
            XCTAssertEqual(RelayPairingResponse.errorCode(body: Data(body.utf8)), .other, body)
        }
        for body in ["", "{}", #"{"error":5}"#, #"["slow_down"]"#, "slow_down", #"{"Error":"slow_down"}"#] {
            XCTAssertEqual(RelayPairingResponse.errorCode(body: Data(body.utf8)), RelayPairingErrorCode.none, body)
        }
        XCTAssertEqual([200, 429, 503, 400, 404, 500, 302].map(RelayPairingResponse.kind(status:)),
                       [.success, .refused, .refused, .stopped, .stopped, .stopped, .stopped])
    }
}

final class RelayPairingRequestTests: XCTestCase {

    func testAMacNameBecomesPrintableASCII() {
        let names: [(String, String)] = [
            ("studio (Mac mini)", "studio (Mac mini)"), ("Zoé’s MacBook Pro", "Zoe's MacBook Pro"),
            ("  padded  ", "padded"), ("“Den” Mac", "\"Den\" Mac"), ("太郎のMac", "???Mac"),
            ("", "Mac"), ("   ", "Mac"), ("tab\there", "tab?here"), ("Ünïcödé", "Unicode"),
        ]
        for (name, expected) in names {
            XCTAssertEqual(RelayPairingRequest.deviceName(from: name), expected, name)
        }
        let long = RelayPairingRequest.deviceName(from: String(repeating: "ab ", count: 40))
        XCTAssertLessThanOrEqual(long.utf8.count, RelayPairingRequest.maxDeviceName)
        XCTAssertFalse(long.hasSuffix(" "))
    }

    func testNoParameterIsEverSentEmpty() throws {
        let key = try RelayPairingFixtures.publicKey()
        for name in ["", "  ", "\u{200B}", "é", "studio"] {
            let body = RelayPairingRequest.deviceAuthorization(publicKey: key,
                                                               deviceName: RelayPairingRequest.deviceName(from: name))
            let fields = try URLFormCodec.decode(body: body)
            XCTAssertEqual(Set(fields.keys), ["client_id", "device_public_key", "device_name"])
            XCTAssertFalse(fields.values.contains { $0.isEmpty }, "'\(name)' gives an empty parameter")
        }
        let token = try URLFormCodec.decode(body: RelayPairingRequest.token(deviceCode: RelaySecret("dc")))
        XCTAssertEqual(token, ["grant_type": RelayPairingRequest.deviceCodeGrant, "device_code": "dc",
                               "client_id": RelayPairingRequest.clientID])
    }

    func testASecretDescribesItselfAsAFixedWord() {
        let secret = RelaySecret("mrd1_marked")
        for text in ["\(secret)", String(describing: secret), String(reflecting: secret)] {
            XCTAssertEqual(text, RelaySecret.redacted)
        }
        var dumped = ""
        dump(secret, to: &dumped)
        XCTAssertTrue(SecretSearch.leaks(of: "mrd1_marked", in: dumped).isEmpty, dumped)
        XCTAssertEqual(secret.reveal(), Array("mrd1_marked".utf8))
    }
}
