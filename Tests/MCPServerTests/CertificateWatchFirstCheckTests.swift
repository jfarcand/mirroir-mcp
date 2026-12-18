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
// ABOUTME: Tests for where the certificate watch's first-check leniency starts and stops: the certificate a renewal replaced,
// ABOUTME: a first check cut short, and a renewal whose key is recorded while a check is reading the logs.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class CertificateWatchFirstCheckTests: XCTestCase {

    private typealias Policy = CertificateWatchPolicy

    private var home = ""
    private var paths: CertificateWatcher.Paths!
    private let hostname = CertificateWatchPolicyTests.hostname
    private let now = CertificateWatchPolicyTests.now
    private let foreignKey = String(repeating: "e", count: 64)
    /// The certificate the installed one renewed: issued sixty days before it, still valid now.
    private let predecessor = ScriptedCertificateLog.entry(id: "18000000000", key: String(repeating: "d", count: 64),
                                                           notBefore: "2026-10-17T19:00:00Z",
                                                           notAfter: "2027-01-15T19:00:00Z")
    private let day: TimeInterval = 86_400

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("first-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: home + "/tls", withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        paths = .init(relayDirectory: home + "/relay", acmeDirectory: home + "/acme",
                      certificatePath: home + "/tls/fullchain.pem")
        try CertSpotterFixtures.leafPEM().write(toFile: paths.certificatePath, atomically: true, encoding: .utf8)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: home)
    }

    private func watcher(_ log: ScriptedCertificateLog) -> CertificateWatcher {
        let now = now
        return CertificateWatcher(hostname: hostname, fetcher: log, paths: paths, now: { now },
                                  random: { $0.lowerBound }, log: { _ in }, onAlarm: { _ in })
    }

    /// The order history as serve leaves it: the order of the predecessor, then the renewal sixty days later, each
    /// recorded through the pruning serve applies, read now.
    private func prunedHistory() -> [ACMEAttemptPolicy.Attempt] {
        let renewal = CertificateWatchPolicyTests.realOrderStart
        let first = ACMEAttemptPolicy.Attempt(at: renewal - 60 * day, hostname: hostname,
                                              directory: EnvConfig.letsEncryptDirectoryURL, outcome: .issued)
        let second = ACMEAttemptPolicy.Attempt(at: renewal, hostname: hostname,
                                               directory: EnvConfig.letsEncryptDirectoryURL, outcome: .issued)
        let afterFirst = ACMEAttemptPolicy.pruned([first], now: first.at)
        return ACMEAttemptPolicy.pruned(afterFirst + [second], now: now)
    }

    private func newAlarms(_ outcome: CertificateWatcher.Outcome) -> [String] {
        if case .checked(let alarms, _) = outcome { return alarms.map(\.id) }
        return ["failed"]
    }

    // MARK: - The certificate a renewal replaced

    func testThePrunedHistoryNoLongerHoldsThePredecessorsOrder() {
        XCTAssertEqual(prunedHistory().map(\.at), [CertificateWatchPolicyTests.realOrderStart])
    }

    func testTheFirstCheckExcusesTheCertificateTheInstalledOneRenewed() throws {
        var acme = ACMEState(directory: EnvConfig.letsEncryptDirectoryURL, hostname: hostname)
        acme.attempts = prunedHistory()
        try acme.save(to: paths.acmeDirectory)
        let real = String(decoding: try CertSpotterFixtures.issuances(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).dropFirst().dropLast()
        let log = ScriptedCertificateLog { [predecessor] cursor, _ in
            cursor == nil ? .ok("[\(predecessor),\(real)]") : .ok("[]")
        }
        XCTAssertEqual(watcher(log).check(), .checked(newAlarms: [], end: .completed))
        XCTAssertFalse(CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory).holdsTunnelOff)
    }

    func testOnlyACertificateForExactlyTheHostnameIssuedBeforeTheInstalledOneIsExcused() throws {
        let installed = try XCTUnwrap(CertificateKeyLedger.installedNotBefore(certificatePath: paths.certificatePath,
                                                                               hostname: hostname))
        let baseline = Policy.Baseline(issuedOrders: [], installedNotBefore: installed)
        func verdict(names: [String], notBefore: Date, baseline: Policy.Baseline?) -> Policy.Verdict {
            Policy.verdict(CertificateWatchPolicyTests.issuance(names: names, notBefore: notBefore),
                           hostname: hostname, knownKeys: [], baseline: baseline, now: now)
        }
        XCTAssertEqual(verdict(names: [hostname], notBefore: installed - 60 * day, baseline: baseline),
                       .issuedBeforeInstalled)
        XCTAssertEqual(verdict(names: ["*.relay.mirroir.dev"], notBefore: installed - 60 * day, baseline: baseline),
                       .foreign, "this Mac never orders a wildcard")
        XCTAssertEqual(verdict(names: [hostname, "other.example"], notBefore: installed - 60 * day,
                               baseline: baseline), .foreign, "this Mac orders one name")
        XCTAssertEqual(verdict(names: [hostname], notBefore: installed + 60, baseline: baseline), .foreign,
                       "issued after the installed one")
        XCTAssertEqual(verdict(names: [hostname], notBefore: installed - 60 * day, baseline: .init()), .foreign,
                       "no installed certificate, no excuse")
        XCTAssertEqual(verdict(names: [hostname], notBefore: installed - 60 * day, baseline: nil), .foreign,
                       "after the first check, no excuse")
    }

    // MARK: - A first check cut short

    func testAFirstCheckEndedByTheRateLimitIsStillTheOnlyLenientOne() throws {
        let expired = ScriptedCertificateLog.entry(id: "2", key: foreignKey, notBefore: "2026-01-01T00:00:00Z",
                                                   notAfter: "2026-04-01T00:00:00Z")
        let real = String(decoding: try CertSpotterFixtures.issuances(), as: UTF8.self)
        let log = ScriptedCertificateLog { cursor, _ in
            switch cursor {
            case nil: return .ok(real, headers: ["x-ratelimit-remaining": "0"])
            case "19060399240": return .ok("[\(expired)]")
            default: return .ok("[]")
            }
        }
        XCTAssertEqual(watcher(log).check(), .checked(newAlarms: [], end: .rateLimited(retryAfter: nil)))
        XCTAssertTrue(CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory).firstCheckDone)
        // The next check reads an expired certificate this Mac did not order: no first-check excuse any more.
        XCTAssertEqual(newAlarms(watcher(log).check()), ["2"])
    }

    func testAFirstCheckThatReadNothingStaysTheFirst() throws {
        let failing = ScriptedCertificateLog { _, _ in throw CertificateWatchError.transport("offline") }
        XCTAssertEqual(watcher(failing).check(), .failed(.transport("offline")))
        XCTAssertFalse(CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory).firstCheckDone)
    }

    func testAFirstCheckCutShortAfterAPageEndsTheLeniency() throws {
        let real = String(decoding: try CertSpotterFixtures.issuances(), as: UTF8.self)
        let log = ScriptedCertificateLog { cursor, _ in
            if cursor == nil { return .ok(real) }
            throw CertificateWatchError.transport("connection reset")
        }
        XCTAssertEqual(watcher(log).check(), .failed(.transport("connection reset")))
        let state = CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory)
        XCTAssertTrue(state.firstCheckDone)
        XCTAssertEqual(state.cursor, "19060399240")
    }

    // MARK: - A renewal during a check

    func testAKeyRecordedWhileTheCheckReadsTheLogsIsOurs() throws {
        let renewalKey = String(repeating: "7", count: 64)
        let acmeDirectory = paths.acmeDirectory
        let hostname = hostname
        let now = now
        _ = watcher(ScriptedCertificateLog { _, _ in .ok("[]") }).check()
        // The renewal records its key after the check read the ledger's first state, then its certificate is logged.
        let log = ScriptedCertificateLog { cursor, _ in
            guard cursor == nil else { return .ok("[]") }
            try CertificateKeyLedger.record(renewalKey, hostname: hostname, source: .ordered, at: now, in: acmeDirectory)
            return .ok("[\(ScriptedCertificateLog.entry(id: "3", key: renewalKey))]")
        }
        XCTAssertEqual(watcher(log).check(), .checked(newAlarms: [], end: .completed))
        XCTAssertFalse(CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory).holdsTunnelOff)
    }
}
