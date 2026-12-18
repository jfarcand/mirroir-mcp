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
// ABOUTME: Tests for `relay trust-certificate` and for what status and doctor say about the certificate watch: an alarm
// ABOUTME: with what to do, an accepted certificate that no longer holds the relay off, and checks that failed.

import XCTest
@testable import mirroir_mcp

final class RelayTrustCertificateTests: XCTestCase {

    private var directory = ""
    private let hostname = CertificateWatchPolicyTests.hostname
    private let now = CertificateWatchPolicyTests.now

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try RelayEnrolmentStore.save(
            RelayEnrolment(relayURL: "https://relay.mirroir.dev", deviceHostname: hostname, trustedCAFile: nil,
                           keyThumbprint: "thumbprint", enrolledAt: now),
            to: directory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    /// An alarm on disk for a certificate whose SHA-256 is `digit` repeated.
    @discardableResult
    private func alarm(_ digit: Character, key: Character = "e", in state: inout CertificateWatchState) -> CertificateAlarm {
        let issuance = CertificateWatchPolicy.Issuance(
            id: "1\(digit)", certSHA256: String(repeating: digit, count: 64), pubkeySHA256: String(repeating: key, count: 64),
            dnsNames: ["*.relay.mirroir.dev"], notBefore: now, notAfter: now + 90 * 86_400)
        let alarm = CertificateAlarm(issuance, detectedAt: now)
        state.alarms.append(alarm)
        return alarm
    }

    func testTheCommandLineNamesThePrefix() throws {
        XCTAssertEqual(try RelayCommand.parseArguments(["trust-certificate", "0b89aa29"]), .trustCertificate("0b89aa29"))
        XCTAssertThrowsError(try RelayCommand.parseArguments(["trust-certificate"])) {
            XCTAssertEqual($0 as? CLIArgumentError,
                           .missingArgument("the start of the certificate's SHA-256", command: "relay"))
        }
        XCTAssertThrowsError(try RelayCommand.parseArguments(["trust-certificate", "0b89aa29", "more"]))
        XCTAssertTrue(RelayCommand.usage.contains("trust-certificate <sha256-prefix>"))
    }

    func testAcceptingACertificateLiftsItsAlarmAndKnowsItsKey() throws {
        var state = CertificateWatchState(hostname: hostname)
        let accepted = alarm("a", in: &state)
        try state.save(to: directory)
        let text = try RelayTrustCertificate.trust(prefix: "AAAAAAAA", directory: directory, now: now)
        XCTAssertTrue(text.contains("Restart serve"), text)
        let saved = CertificateWatchState.load(hostname: hostname, from: directory)
        XCTAssertFalse(saved.holdsTunnelOff)
        XCTAssertEqual(saved.alarms.first?.trustedAt, now)
        XCTAssertEqual(saved.trustedKeys, [accepted.pubkeySHA256])
        XCTAssertFalse(RelayCertificateWatchStartup.alarmHoldsTunnelOff(hostname: hostname, directory: directory,
                                                                         notifier: KeptNotifications()))
    }

    func testAPrefixMustBeLongHexAndNameOneOpenAlarm() throws {
        XCTAssertThrowsError(try RelayTrustCertificate.trust(prefix: "aaaaaaaa", directory: directory, now: now)) {
            XCTAssertEqual($0 as? RelayTrustCertificate.Failure, .noAlarm)
        }
        var state = CertificateWatchState(hostname: hostname)
        alarm("a", in: &state)
        alarm("b", in: &state)
        state.alarms[1] = CertificateAlarm(.init(id: "1c", certSHA256: "aaaaaaaa" + String(repeating: "c", count: 56),
                                                 pubkeySHA256: String(repeating: "f", count: 64), dnsNames: [hostname],
                                                 notBefore: now, notAfter: now + 1), detectedAt: now)
        try state.save(to: directory)
        let cases: [(String, RelayTrustCertificate.Failure)] = [
            ("aaaa", .tooShort(4)),
            ("not-hex!", .notHex("not-hex!")),
            ("aaaaaaaa", .ambiguous("aaaaaaaa", matches: ["aaaaaaaaaaaaaaaa", "aaaaaaaacccccccc"])),
            ("dddddddd", .noMatch("dddddddd", open: ["aaaaaaaaaaaaaaaa", "aaaaaaaacccccccc"])),
        ]
        for (prefix, expected) in cases {
            XCTAssertThrowsError(try RelayTrustCertificate.trust(prefix: prefix, directory: directory, now: now)) {
                XCTAssertEqual($0 as? RelayTrustCertificate.Failure, expected, prefix)
            }
        }
        let text = try RelayTrustCertificate.trust(prefix: "aaaaaaaaa", directory: directory, now: now)
        XCTAssertTrue(text.contains("1 other alarm(s) still keep the relay off"), text)
        XCTAssertTrue(CertificateWatchState.load(hostname: hostname, from: directory).holdsTunnelOff)
    }

    func testANotEnrolledMacHasNothingToAccept() throws {
        try FileManager.default.removeItem(atPath: directory + "/" + RelayEnrolmentStore.fileName)
        XCTAssertThrowsError(try RelayTrustCertificate.trust(prefix: "aaaaaaaa", directory: directory, now: now)) {
            XCTAssertEqual($0 as? RelayTrustCertificate.Failure, .notEnrolled)
        }
    }

    func testStatusAndDoctorShowAnAlarmWithWhatToDo() throws {
        var state = CertificateWatchState(hostname: hostname)
        alarm("a", in: &state)
        state.lastCheckedAt = now
        let lines = CertificateWatchReport.lines(state, hostname: hostname, now: now).joined(separator: "\n")
        XCTAssertTrue(lines.contains("ALARM"), lines)
        XCTAssertTrue(lines.contains("relay trust-certificate aaaaaaaaaaaaaaaa"), lines)
        XCTAssertTrue(lines.contains("impersonate this Mac"), lines)
        XCTAssertTrue(lines.contains("--new-key"), lines)
        let check = CertificateWatchReport.check(state, hostname: hostname, now: now)
        XCTAssertEqual(check.status, .failed)
        XCTAssertTrue(check.fixHint?.contains("trust-certificate") ?? false)
        try state.save(to: directory)
        let doctor = DoctorRelayCheck.certificateChecks(directory: directory, certificatePath: directory + "/none.pem",
                                                        acmeDirectory: directory + "/acme", now: now)
        XCTAssertEqual(doctor.map(\.name), [RelayCertificateReport.doctorName, CertificateWatchReport.doctorName])
        XCTAssertEqual(doctor.last?.status, .failed)
    }

    func testStatusSaysWhenTheLogsWereLastReadOrWhyNot() {
        XCTAssertTrue(CertificateWatchReport.lines(nil, hostname: hostname, now: now)[0].contains("not checked yet"))
        var state = CertificateWatchState(hostname: hostname)
        state.lastCheckedAt = now
        let checked = CertificateWatchReport.lines(state, hostname: hostname, now: now)[0]
        XCTAssertEqual(checked, "Certificate watch: last checked 2026-12-18T20:50:00Z; no certificate this Mac did "
                       + "not order")
        XCTAssertEqual(CertificateWatchReport.check(state, hostname: hostname, now: now).status, .passed)
        state.lastError = CertificateWatchError.httpStatus(503).localizedDescription
        state.lastErrorAt = now + 3_600
        XCTAssertEqual(CertificateWatchReport.lines(state, hostname: hostname, now: now)[0],
                       "Certificate watch: not checked since 2026-12-18T20:50:00Z: Cert Spotter answered HTTP 503")
    }
    func testAnAlarmTheWatchSavesWhileTheOwnerAcceptsAnotherIsKept() throws {
        var state = CertificateWatchState(hostname: hostname)
        alarm("a", in: &state)
        state.cursor = "10"
        try state.save(to: directory)
        let directory = directory
        let now = now
        let answered = expectation(description: "trust-certificate returned")
        // The watch holds the record's lock while it saves a second alarm; trust-certificate waits for it.
        try FileLock.withExclusiveLock(at: CertificateWatchState.lockPath(in: directory)) {
            DispatchQueue.global().async {
                do {
                    _ = try RelayTrustCertificate.trust(prefix: "aaaaaaaa", directory: directory, now: now)
                } catch {
                    XCTFail("trust-certificate failed: \(error)")
                }
                answered.fulfill()
            }
            Thread.sleep(forTimeInterval: 0.2)
            var watched = CertificateWatchState.load(hostname: hostname, from: directory)
            XCTAssertNil(watched.alarms.first?.trustedAt, "trust-certificate waits for the lock before it reads")
            alarm("b", key: "f", in: &watched)
            watched.cursor = "20"
            try watched.save(to: directory)
        }
        wait(for: [answered], timeout: 10)
        let saved = CertificateWatchState.load(hostname: hostname, from: directory)
        XCTAssertEqual(saved.openAlarms.map(\.id), ["1b"], "the second alarm still holds the tunnel off")
        XCTAssertEqual(saved.alarms.first { $0.id == "1a" }?.trustedAt, now)
        XCTAssertEqual(saved.cursor, "20", "the watch's cursor is not rolled back")
    }

    func testAWatchThatStoppedCheckingIsAWarningAndAFailedCheckRetriesAboutAnHourLater() {
        var state = CertificateWatchState(hostname: hostname)
        state.lastCheckedAt = now - CertificateWatchPolicy.staleAfter - 60
        let stale = CertificateWatchReport.check(state, hostname: hostname, now: now)
        XCTAssertEqual(stale.status, .warned)
        XCTAssertTrue(stale.detail.hasPrefix("not checked since"), stale.detail)
        XCTAssertTrue(CertificateWatchReport.lines(state, hostname: hostname, now: now)[0].contains("not checked since"))
        state.lastCheckedAt = now - CertificateWatchPolicy.checkInterval
        XCTAssertEqual(CertificateWatchReport.check(state, hostname: hostname, now: now).status, .passed)
        state.lastError = CertificateWatchError.httpStatus(503).localizedDescription
        state.lastErrorAt = now
        let failed = CertificateWatchReport.check(state, hostname: hostname, now: now)
        XCTAssertEqual(failed.status, .warned)
        XCTAssertTrue(failed.fixHint?.contains("about an hour later") ?? false, failed.fixHint ?? "")
    }

    func testARequestToCertSpotterIsBoundedInAll() {
        let configuration = CertSpotterClient.configuration()
        XCTAssertEqual(configuration.timeoutIntervalForRequest, CertSpotterClient.requestTimeout)
        XCTAssertEqual(configuration.timeoutIntervalForResource, CertSpotterClient.resourceTimeout)
        XCTAssertLessThan(CertSpotterClient.resourceTimeout, CertificateWatchPolicy.checkInterval)
    }

    /// SSLMate asked for a User-Agent that says how to reach the project.
    func testARequestToCertSpotterSaysWhoAsksAndHowToReachThem() {
        let agent = CertSpotterClient.configuration().httpAdditionalHeaders?["User-Agent"] as? String
        XCTAssertEqual(agent, CertSpotterClient.userAgent)
        XCTAssertTrue(CertSpotterClient.userAgent.contains("https://mirroir.dev/"))
        XCTAssertTrue(CertSpotterClient.userAgent.contains(MirroirVersion.current))
    }
}
