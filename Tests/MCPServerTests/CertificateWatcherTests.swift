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
// ABOUTME: Tests for the certificate watcher against a scripted Cert Spotter: the cursor across pages and restarts, the first
// ABOUTME: check's leniency, the alarm on disk and the held-off tunnel, and failures that never raise an alarm.

import HelperLib
import XCTest
@testable import mirroir_mcp

/// Stands in for Cert Spotter. A test double because the unit tests must never reach the live API:
/// its answers change as certificates are logged, and it rate-limits. Each call gets the cursor and
/// how many calls came before, and answers as a test scripts it.
final class ScriptedCertificateLog: CertificateLogFetching, @unchecked Sendable {
    // @unchecked Sendable: `cursors` is guarded by `lock`.
    private let lock = NSLock()
    private var cursors: [String?] = []
    private let answer: @Sendable (String?, Int) throws -> CertificateLogResponse

    init(answer: @escaping @Sendable (String?, Int) throws -> CertificateLogResponse) {
        self.answer = answer
    }

    /// The cursor of each request, in order.
    var asked: [String?] { lock.withLock { cursors } }

    func issuances(hostname: String, after cursor: String?) throws -> CertificateLogResponse {
        let index = lock.withLock { () -> Int in
            cursors.append(cursor)
            return cursors.count - 1
        }
        return try answer(cursor, index)
    }

    /// One issuance as Cert Spotter writes it.
    static func entry(id: String, key: String, names: [String] = [CertificateWatchPolicyTests.hostname],
                      notBefore: String = "2026-12-17T10:00:00Z", notAfter: String = "2027-03-17T10:00:00Z") -> String {
        let names = names.map { "\"\($0)\"" }.joined(separator: ",")
        return "{\"id\":\"\(id)\",\"cert_sha256\":\"\(String(repeating: String(id.suffix(1)), count: 64))\","
            + "\"pubkey_sha256\":\"\(key)\",\"dns_names\":[\(names)],\"not_before\":\"\(notBefore)\","
            + "\"not_after\":\"\(notAfter)\",\"revoked\":false}"
    }
}

extension CertificateLogResponse {
    /// A 200 with `body`; header names lowercased, as the client keeps them.
    static func ok(_ body: String, headers: [String: String] = [:]) -> CertificateLogResponse {
        CertificateLogResponse(status: 200, headers: headers, body: Data(body.utf8))
    }
}

/// Keeps the notifications serve would show, instead of showing them.
final class KeptNotifications: UserNotifying, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String] = []

    var titles: [String] { lock.withLock { kept } }

    func notify(title: String, message: String) -> Bool {
        lock.withLock { kept.append(title) }
        return true
    }
}

final class CertificateWatcherTests: XCTestCase {

    private var home = ""
    private var paths: CertificateWatcher.Paths!
    private let hostname = CertificateWatchPolicyTests.hostname
    private let now = CertificateWatchPolicyTests.now
    private let foreignKey = String(repeating: "e", count: 64)

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        paths = .init(relayDirectory: home + "/relay", acmeDirectory: home + "/acme",
                      certificatePath: home + "/tls/fullchain.pem")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: home)
    }

    private func watcher(_ log: ScriptedCertificateLog, alarms: AlarmBox = AlarmBox()) -> CertificateWatcher {
        let now = now
        return CertificateWatcher(hostname: hostname, fetcher: log, paths: paths, now: { now }, random: { $0.lowerBound },
                                  log: { _ in }, onAlarm: { alarms.add($0) })
    }

    /// SSLMate asked that Macs not all check at the same minute: the first check is drawn over a whole hour.
    func testTheFirstCheckIsDrawnOverTheWholeHour() {
        let drawn = RangeBox()
        let log = ScriptedCertificateLog { _, _ in CertificateLogResponse(status: 200, headers: [:], body: Data("[]".utf8)) }
        let watcher = CertificateWatcher(hostname: hostname, fetcher: log, paths: paths,
                                         random: { drawn.add($0); return $0.lowerBound }, log: { _ in }, onAlarm: { _ in })
        watcher.start()
        watcher.stop()
        XCTAssertEqual(drawn.ranges.first, CertificateWatchPolicy.firstCheckSpread)
        XCTAssertEqual(CertificateWatchPolicy.firstCheckSpread.upperBound - CertificateWatchPolicy.firstCheckSpread.lowerBound,
                       CertificateWatchPolicy.checkInterval)
    }

    /// The ranges a watcher drew its delays from.
    final class RangeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [ClosedRange<TimeInterval>] = []
        func add(_ range: ClosedRange<TimeInterval>) { lock.withLock { kept.append(range) } }
        var ranges: [ClosedRange<TimeInterval>] { lock.withLock { kept } }
    }

    /// The alarms a watcher raised.
    final class AlarmBox: @unchecked Sendable {
        private let lock = NSLock()
        private var raised: [CertificateAlarm] = []
        var all: [CertificateAlarm] { lock.withLock { raised } }
        func add(_ alarms: [CertificateAlarm]) { lock.withLock { raised += alarms } }
    }

    /// The real certificate installed for the public listener, as serve leaves it.
    private func installRealCertificate() throws {
        try FileManager.default.createDirectory(atPath: home + "/tls", withIntermediateDirectories: true)
        try CertSpotterFixtures.leafPEM().write(toFile: paths.certificatePath, atomically: true, encoding: .utf8)
    }

    private func realReplyThenEnd() throws -> ScriptedCertificateLog {
        let real = String(decoding: try CertSpotterFixtures.issuances(), as: UTF8.self)
        return ScriptedCertificateLog { cursor, _ in cursor == nil ? .ok(real) : .ok("[]") }
    }

    func testTheInstalledCertificateIsOursAndTheCursorReachesTheEnd() throws {
        try installRealCertificate()
        let log = try realReplyThenEnd()
        let alarms = AlarmBox()
        XCTAssertEqual(watcher(log, alarms: alarms).check(), .checked(newAlarms: [], end: .completed))
        XCTAssertEqual(log.asked, [nil, "19060399240"], "pages until an empty one")
        XCTAssertTrue(alarms.all.isEmpty)
        let state = CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory)
        XCTAssertEqual(state.cursor, "19060399240")
        XCTAssertTrue(state.firstCheckDone)
        XCTAssertEqual(state.lastCheckedAt, now)
        XCTAssertEqual(try CertificateKeyLedger.keys(for: hostname, in: paths.acmeDirectory),
                       [CertificateWatchPolicyTests.realKey])
    }

    func testOnTheFirstCheckARecordedOrderExcusesAnUnknownKey() throws {
        var acme = ACMEState(directory: EnvConfig.letsEncryptDirectoryURL, hostname: hostname)
        acme.attempts = [ACMEAttemptPolicy.Attempt(at: CertificateWatchPolicyTests.realOrderStart, hostname: hostname,
                               directory: EnvConfig.letsEncryptDirectoryURL, outcome: .issued)]
        try acme.save(to: paths.acmeDirectory)
        let alarms = AlarmBox()
        XCTAssertEqual(watcher(try realReplyThenEnd(), alarms: alarms).check(), .checked(newAlarms: [], end: .completed))
        XCTAssertTrue(alarms.all.isEmpty)
    }

    func testOnTheFirstCheckAnUnexplainedKeyRaisesTheAlarmAndItIsOnDiskBeforeAnyoneIsTold() throws {
        let alarms = AlarmBox()
        let relayDirectory = paths.relayDirectory
        let log = try realReplyThenEnd()
        let watcher = CertificateWatcher(
            hostname: hostname, fetcher: log, paths: paths, now: { [now] in now }, random: { $0.lowerBound },
            log: { _ in }, onAlarm: { raised in
                XCTAssertEqual(CertificateWatchState.load(from: relayDirectory)?.openAlarms, raised)
                alarms.add(raised)
            })
        guard case .checked(let raised, _) = watcher.check() else { return XCTFail("no check") }
        XCTAssertEqual(raised.map(\.pubkeySHA256), [CertificateWatchPolicyTests.realKey])
        XCTAssertEqual(alarms.all, raised)
        let state = CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory)
        XCTAssertTrue(state.holdsTunnelOff)
        let attributes = try FileManager.default.attributesOfItem(atPath: CertificateWatchState.path(in: paths.relayDirectory))
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testAfterTheFirstCheckANewForeignCertificateRaisesTheAlarmOnceAcrossRestarts() throws {
        try installRealCertificate()
        _ = watcher(try realReplyThenEnd()).check()
        let foreign = ScriptedCertificateLog.entry(id: "19100000000", key: foreignKey,
                                                   names: ["*.relay.mirroir.dev"])
        let later = ScriptedCertificateLog { cursor, _ in
            cursor == "19060399240" ? .ok("[\(foreign)]") : .ok("[]")
        }
        let alarms = AlarmBox()
        guard case .checked(let raised, _) = watcher(later, alarms: alarms).check() else { return XCTFail("no check") }
        XCTAssertEqual(raised.map(\.id), ["19100000000"])
        // A restarted serve resumes from the cursor and does not raise it again.
        let restarted = AlarmBox()
        XCTAssertEqual(watcher(later, alarms: restarted).check(), .checked(newAlarms: [], end: .completed))
        XCTAssertTrue(restarted.all.isEmpty)
        XCTAssertEqual(later.asked.last, "19100000000")
        XCTAssertTrue(CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory).holdsTunnelOff)
    }

    func testFailuresAreRecordedAndNeverRaiseAnAlarm() throws {
        let failures: [(ScriptedCertificateLog, CertificateWatchError)] = [
            (ScriptedCertificateLog { _, _ in throw CertificateWatchError.transport("timed out") }, .transport("timed out")),
            (ScriptedCertificateLog { _, _ in CertificateLogResponse(status: 429, headers: ["retry-after": "7200"],
                                                                     body: Data()) },
             .rateLimited(retryAfter: 7_200)),
            (ScriptedCertificateLog { _, _ in CertificateLogResponse(status: 502, headers: [:], body: Data()) },
             .httpStatus(502)),
            (ScriptedCertificateLog { _, _ in .ok("{\"error\":true}") }, .malformed("not a list of issuances")),
        ]
        for (log, expected) in failures {
            let alarms = AlarmBox()
            XCTAssertEqual(watcher(log, alarms: alarms).check(), .failed(expected))
            XCTAssertTrue(alarms.all.isEmpty)
            let state = CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory)
            XCTAssertEqual(state.lastError, expected.localizedDescription)
            XCTAssertFalse(state.holdsTunnelOff)
            XCTAssertNil(state.cursor)
            XCTAssertEqual(CertificateWatchReport.check(state, hostname: hostname, now: now).status, .warned)
        }
    }

    func testAFailureMidwayKeepsWhatWasReadBeforeIt() throws {
        let foreign = ScriptedCertificateLog.entry(id: "5", key: foreignKey)
        // Past the first check, so the foreign key is not excused.
        var state = CertificateWatchState(hostname: hostname)
        state.firstCheckDone = true
        state.cursor = "4"
        try state.save(to: paths.relayDirectory)
        let log = ScriptedCertificateLog { _, index in
            if index == 0 { return .ok("[\(foreign)]") }
            throw CertificateWatchError.transport("connection reset")
        }
        let alarms = AlarmBox()
        XCTAssertEqual(watcher(log, alarms: alarms).check(), .failed(.transport("connection reset")))
        XCTAssertEqual(alarms.all.map(\.id), ["5"])
        let saved = CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory)
        XCTAssertEqual(saved.cursor, "5")
        XCTAssertTrue(saved.holdsTunnelOff)
    }

    func testAnExhaustedWindowStopsPagingUntilTheNextCheck() throws {
        let log = ScriptedCertificateLog { _, index in
            .ok("[\(ScriptedCertificateLog.entry(id: "\(index + 1)", key: CertificateWatchPolicyTests.realKey))]",
                headers: ["x-ratelimit-remaining": "0"])
        }
        try installRealCertificate()
        XCTAssertEqual(watcher(log).check(), .checked(newAlarms: [], end: .rateLimited(retryAfter: nil)))
        XCTAssertEqual(log.asked.count, 1)
    }

    func testAnOpenAlarmHoldsTheTunnelOffAtStartAndAnAcceptedOneDoesNot() throws {
        let notifier = KeptNotifications()
        XCTAssertFalse(RelayCertificateWatchStartup.alarmHoldsTunnelOff(hostname: hostname,
                                                                         directory: paths.relayDirectory,
                                                                         notifier: notifier))
        var state = CertificateWatchState(hostname: hostname)
        state.alarms = [CertificateAlarm(CertificateWatchPolicyTests.issuance(key: foreignKey), detectedAt: now)]
        try state.save(to: paths.relayDirectory)
        XCTAssertTrue(RelayCertificateWatchStartup.alarmHoldsTunnelOff(hostname: hostname,
                                                                        directory: paths.relayDirectory,
                                                                        notifier: notifier))
        XCTAssertEqual(notifier.titles.count, 1)
        let tunnel = try XCTUnwrap(RelayTunnelState.load(from: paths.relayDirectory))
        XCTAssertEqual(tunnel.phase, .stopped)
        XCTAssertTrue(tunnel.detail.contains("did not order"))
        // Another hostname's alarm, left from before enrolling again, holds nothing off.
        XCTAssertFalse(RelayCertificateWatchStartup.alarmHoldsTunnelOff(hostname: "other.relay.mirroir.dev",
                                                                         directory: paths.relayDirectory,
                                                                         notifier: notifier))
        state.alarms[0].trustedAt = now
        try state.save(to: paths.relayDirectory)
        XCTAssertFalse(RelayCertificateWatchStartup.alarmHoldsTunnelOff(hostname: hostname,
                                                                         directory: paths.relayDirectory,
                                                                         notifier: notifier))
    }

    func testAnAnswerWrittenDuringACheckIsKept() throws {
        var state = CertificateWatchState(hostname: hostname)
        state.firstCheckDone = true
        state.alarms = [CertificateAlarm(CertificateWatchPolicyTests.issuance(key: foreignKey), detectedAt: now)]
        try state.save(to: paths.relayDirectory)
        let relayDirectory = paths.relayDirectory
        let hostname = hostname
        let foreignKey = foreignKey
        // The owner accepts the certificate while the check waits for Cert Spotter.
        let log = ScriptedCertificateLog { _, _ in
            var answered = CertificateWatchState.load(hostname: hostname, from: relayDirectory)
            answered.alarms[0].trustedAt = Date()
            answered.trustedKeys = [foreignKey]
            try answered.save(to: relayDirectory)
            return .ok("[]")
        }
        _ = watcher(log).check()
        let saved = CertificateWatchState.load(hostname: hostname, from: relayDirectory)
        XCTAssertFalse(saved.holdsTunnelOff)
        XCTAssertEqual(saved.trustedKeys, [foreignKey])
    }
}
