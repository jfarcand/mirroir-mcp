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
// ABOUTME: Tests for the certificate watch's rules on a real Cert Spotter reply: ours, foreign, the first check's leniency,
// ABOUTME: wildcards, expired entries, malformed replies, 429 and Retry-After, the request and the SPKI digest of a real leaf.

import CryptoKit
import XCTest
@testable import mirroir_mcp

final class CertificateWatchPolicyTests: XCTestCase {

    private typealias Policy = CertificateWatchPolicy

    static let hostname = "4sesembvkosw6o3t.relay.mirroir.dev"
    /// The real certificate's key digest, as Cert Spotter gives it and as the leaf's SPKI hashes.
    static let realKey = "4f6452a5f0779d3e594554e482862877f8eb6e2a8c1e9032acdbe571cd969784"
    /// When this Mac's order for the real certificate started, from its ACME state: 58 minutes after the not-before.
    static let realOrderStart = Date(timeIntervalSince1970: 1_797_454_403)
    /// Two days after the real certificate was issued.
    static let now = Date(timeIntervalSince1970: 1_797_627_000)

    private func reply(_ body: Data, status: Int = 200, headers: [String: String] = [:]) -> CertificateLogResponse {
        CertificateLogResponse(status: status, headers: headers.reduce(into: [:]) { $0[$1.key.lowercased()] = $1.value },
                               body: body)
    }

    private func realPage() throws -> Policy.Page {
        try Policy.page(of: reply(try CertSpotterFixtures.issuances()), now: Self.now)
    }

    /// An issuance for the hostname with another key, valid from `notBefore` for 90 days.
    static func issuance(id: String = "20000000000", key: String = String(repeating: "ab", count: 32),
                         names: [String] = [hostname], notBefore: Date = now) -> CertificateWatchPolicy.Issuance {
        Policy.Issuance(id: id, certSHA256: String(repeating: "cd", count: 32), pubkeySHA256: key, dnsNames: names,
                        notBefore: notBefore, notAfter: notBefore + 90 * 86_400)
    }

    // MARK: - Reading a reply

    func testTheRealReplyReads() throws {
        let page = try realPage()
        XCTAssertEqual(page.issuances.count, 1)
        let issuance = try XCTUnwrap(page.issuances.first)
        XCTAssertEqual(issuance.id, "19060399240")
        XCTAssertEqual(issuance.pubkeySHA256, Self.realKey)
        XCTAssertEqual(issuance.dnsNames, [Self.hostname])
        XCTAssertEqual(issuance.notBefore, ISO8601DateFormatter().date(from: "2026-12-16T19:54:57Z"))
        XCTAssertFalse(page.rateLimitReached)
    }

    func testTheRealCertificateIsOursByItsKey() throws {
        let issuance = try XCTUnwrap(try realPage().issuances.first)
        XCTAssertEqual(Policy.verdict(issuance, hostname: Self.hostname, knownKeys: [Self.realKey], baseline: nil,
                                      now: Self.now), .ours)
        XCTAssertEqual(Policy.verdict(issuance, hostname: Self.hostname, knownKeys: [], baseline: nil,
                                      now: Self.now), .foreign,
                       "after the first check, an unknown key is foreign whatever the order history says")
    }

    func testTheFirstCheckExcusesACertificateFromARecordedOrderDespiteTheIssuersBackdate() throws {
        let issuance = try XCTUnwrap(try realPage().issuances.first)
        XCTAssertEqual(Policy.verdict(issuance, hostname: Self.hostname, knownKeys: [],
                                      baseline: .init(issuedOrders: [Self.realOrderStart]),
                                      now: Self.now), .issuedToThisMac)
        XCTAssertEqual(Policy.verdict(issuance, hostname: Self.hostname, knownKeys: [],
                                      baseline: .init(issuedOrders: [Self.realOrderStart + 3 * 3_600]),
                                      now: Self.now), .foreign,
                       "an order hours away does not excuse it")
        XCTAssertEqual(Policy.verdict(issuance, hostname: Self.hostname, knownKeys: [], baseline: .init(),
                                      now: Self.now), .foreign)
    }

    func testTheFirstCheckIgnoresExpiredCertificatesAndLaterChecksDoNot() {
        let old = Self.issuance(notBefore: Self.now - 200 * 86_400)
        XCTAssertEqual(Policy.verdict(old, hostname: Self.hostname, knownKeys: [], baseline: .init(),
                                      now: Self.now), .expiredBeforeWatch)
        XCTAssertEqual(Policy.verdict(old, hostname: Self.hostname, knownKeys: [], baseline: nil,
                                      now: Self.now), .foreign)
    }

    func testAWildcardCoveringTheHostnameIsJudgedAndOneForAnotherLevelIsNot() {
        let wildcard = Self.issuance(names: ["*.relay.mirroir.dev"])
        XCTAssertEqual(Policy.verdict(wildcard, hostname: Self.hostname, knownKeys: [], baseline: nil,
                                      now: Self.now), .foreign)
        let deeper = Self.issuance(names: ["*.\(Self.hostname)"])
        XCTAssertEqual(Policy.verdict(deeper, hostname: Self.hostname, knownKeys: [], baseline: nil,
                                      now: Self.now), .otherName)
        XCTAssertTrue(Policy.covers("4SESEMBVKOSW6O3T.relay.mirroir.dev", hostname: Self.hostname))
        XCTAssertFalse(Policy.covers("*.mirroir.dev", hostname: Self.hostname))
        XCTAssertFalse(Policy.covers("relay.mirroir.dev", hostname: Self.hostname))
    }

    func testForeignKeepsOnlyTheForeignOnes() throws {
        let ours = try XCTUnwrap(try realPage().issuances.first)
        let theirs = Self.issuance()
        XCTAssertEqual(Policy.foreign([ours, theirs], hostname: Self.hostname, knownKeys: [Self.realKey],
                                      baseline: nil, now: Self.now), [theirs])
    }

    func testAMalformedReplyIsRefusedWhole() {
        let bodies = ["{\"not\":\"a list\"}", "<html>", "",
                      // One entry without a key digest refuses the page: nothing is concluded from half of it.
                      "[{\"id\":\"1\",\"cert_sha256\":\"\(String(repeating: "a", count: 64))\",\"dns_names\":[],"
                          + "\"not_before\":\"2026-12-16T19:54:57Z\",\"not_after\":\"2027-03-16T19:54:56Z\"}]",
                      "[{\"id\":\"1\",\"cert_sha256\":\"zz\",\"pubkey_sha256\":\"zz\",\"dns_names\":[],"
                          + "\"not_before\":\"2026-12-16T19:54:57Z\",\"not_after\":\"2027-03-16T19:54:56Z\"}]"]
        for body in bodies {
            XCTAssertThrowsError(try Policy.page(of: reply(Data(body.utf8)), now: Self.now), body) { error in
                guard case .malformed = error as? CertificateWatchError else { return XCTFail("\(error)") }
            }
        }
    }

    func testAnEmptyListIsTheEndOfTheLog() throws {
        XCTAssertEqual(try Policy.page(of: reply(Data("[]".utf8)), now: Self.now).issuances, [])
    }

    func testA429CarriesItsRetryAfterAndOtherStatusesFail() {
        XCTAssertThrowsError(try Policy.page(of: reply(Data(), status: 429, headers: ["Retry-After": "120"]),
                                             now: Self.now)) {
            XCTAssertEqual($0 as? CertificateWatchError, .rateLimited(retryAfter: 120))
        }
        XCTAssertThrowsError(try Policy.page(of: reply(Data(), status: 429), now: Self.now)) {
            XCTAssertEqual($0 as? CertificateWatchError, .rateLimited(retryAfter: nil))
        }
        XCTAssertThrowsError(try Policy.page(of: reply(Data(), status: 503), now: Self.now)) {
            XCTAssertEqual($0 as? CertificateWatchError, .httpStatus(503))
        }
    }

    func testAnExhaustedWindowIsNoticed() throws {
        let page = try Policy.page(of: reply(Data("[]".utf8), headers: ["X-RateLimit-Remaining": "0"]), now: Self.now)
        XCTAssertTrue(page.rateLimitReached)
    }

    func testRetryAfterReadsSecondsAndDatesWithinBounds() {
        XCTAssertEqual(Policy.retryAfter("30", now: Self.now), 30)
        XCTAssertEqual(Policy.retryAfter("999999999", now: Self.now), Policy.maxRetryAfter)
        XCTAssertNil(Policy.retryAfter(nil, now: Self.now))
        XCTAssertNil(Policy.retryAfter("soon", now: Self.now))
        let date = Date(timeIntervalSince1970: 1_797_627_600) // now + 600 s
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        XCTAssertEqual(Policy.retryAfter(formatter.string(from: date), now: Self.now), 600)
    }

    func testTheNextCheckWaitsAnHourAndHonoursALongerRetryAfter() {
        XCTAssertEqual(Policy.delay(after: .completed), Policy.checkInterval)
        XCTAssertEqual(Policy.delay(after: .failed), Policy.checkInterval)
        XCTAssertEqual(Policy.delay(after: .rateLimited(retryAfter: 30)), Policy.checkInterval)
        XCTAssertEqual(Policy.delay(after: .rateLimited(retryAfter: 7_200)), 7_200)
        XCTAssertEqual(Policy.delay(after: .rateLimited(retryAfter: 10 * 86_400)), Policy.maxRetryAfter)
    }

    // MARK: - The request and the key digest

    func testTheRequestAsksForWildcardsAndNamesAndCarriesTheKeyOnlyWhenSet() throws {
        let plain = try XCTUnwrap(CertSpotterClient.request(hostname: Self.hostname, after: nil, apiKey: ""))
        let url = try XCTUnwrap(plain.url?.absoluteString)
        XCTAssertEqual(url, "https://api.certspotter.com/v1/issuances?domain=\(Self.hostname)"
                       + "&match_wildcards=true&expand=dns_names")
        XCTAssertNil(plain.value(forHTTPHeaderField: "Authorization"))
        let keyed = try XCTUnwrap(CertSpotterClient.request(hostname: Self.hostname, after: "19060399240",
                                                            apiKey: "k_test"))
        XCTAssertTrue(try XCTUnwrap(keyed.url?.absoluteString).hasSuffix("&after=19060399240"))
        XCTAssertEqual(keyed.value(forHTTPHeaderField: "Authorization"), "Bearer k_test")
    }

    func testTheRealLeafsSubjectPublicKeyInfoHashesToCertSpottersDigest() throws {
        let pem = try CertSpotterFixtures.leafPEM()
        let leaf = try XCTUnwrap(try TLSIdentityLoader.parseCertificates(pem).first)
        let der = Array(SecCertificateCopyData(leaf) as Data)
        XCTAssertEqual(CertificateKeyLedger.spkiSHA256(ofCertificate: der), Self.realKey)
        XCTAssertNil(CertificateKeyLedger.spkiSHA256(ofCertificate: Array(der.prefix(40))))
    }

    func testAP256KeysDigestIsThatOfItsSubjectPublicKeyInfo() {
        let key = P256.Signing.PrivateKey().publicKey
        let expected = SHA256.hash(data: key.derRepresentation).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(CertificateKeyLedger.spkiSHA256(of: key), expected)
        XCTAssertTrue(Policy.isSHA256Hex(expected))
    }
}

/// The real Cert Spotter data in Tests/Fixtures/cert-spotter.
enum CertSpotterFixtures {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/cert-spotter")

    static func issuances() throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("issuances-4sesembvkosw6o3t.json"))
    }

    static func leafPEM() throws -> String {
        try String(contentsOf: root.appendingPathComponent("leaf-4sesembvkosw6o3t.pem"), encoding: .utf8)
    }
}
