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
// ABOUTME: Doctor's relay check: enrolled or not, the hostname, the device key, and the tunnel's last state.
// ABOUTME: Real files in a temporary directory and a software key; no relay is dialled.

import XCTest
@testable import mirroir_mcp

final class DoctorRelayCheckTests: XCTestCase {

    private var directory: String!
    private var store: InMemoryKeyStore!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "doctor-relay-\(UUID().uuidString)"
        store = InMemoryKeyStore()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func verdict(enabled: Bool, keyStore: (any RelayDeviceKeyStoring)? = nil) -> DoctorCheck {
        DoctorRelayCheck.verdict(enabled: enabled, directory: directory, keyStore: keyStore ?? store, now: now)
    }

    /// Enrol on disk with `key`, the way `relay enroll` leaves it.
    private func enrol(with key: any RelayDeviceKey) throws {
        try RelayEnrolmentStore.save(
            RelayEnrolment(relayURL: "https://tunnel.relay.example", deviceHostname: "abc123.relay.example",
                           trustedCAFile: nil, keyThumbprint: RelayTunnelSignature.thumbprintText(of: key),
                           enrolledAt: now),
            to: directory)
    }

    private func report(_ phase: RelayTunnelState.Phase, _ detail: String, pid: Int32 = getpid()) throws {
        try RelayTunnelState(phase: phase, detail: detail, at: now.addingTimeInterval(-42), pid: pid).save(to: directory)
    }

    /// The line a serve in the certificate back-off logs and records, as `RelayServe` writes it.
    private var certificateBackOffLine: String {
        RelayServe.describe(.certificateBackOff(detail: "expired"), relay: "https://tunnel.relay.example",
                            expectedHostname: "abc123.relay.example")
    }

    func testOffAndNotEnrolledPasses() {
        let check = verdict(enabled: false)
        XCTAssertEqual(check.name, "Relay")
        XCTAssertEqual(check.status, .passed)
        XCTAssertTrue(check.detail.hasPrefix("off, not enrolled"), check.detail)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory), "the check creates nothing")
    }

    func testServeSetToUseARelayThisMacNeverEnrolledWithFails() {
        let check = verdict(enabled: true)
        XCTAssertEqual(check.status, .failed)
        XCTAssertTrue(check.fixHint?.contains("relay enroll") ?? false)
    }

    func testEnrolledShowsTheHostnameTheKeyAndTheTunnel() throws {
        try enrol(with: try store.createKey(.active))
        var check = verdict(enabled: false)
        XCTAssertEqual(check.status, .passed)
        XCTAssertTrue(check.detail.contains("enrolled with https://tunnel.relay.example as abc123.relay.example"),
                      check.detail)
        XCTAssertTrue(check.detail.contains("device key present (Secure Enclave)"), check.detail)
        XCTAssertTrue(check.detail.contains("serve does not use it"), check.detail)

        check = verdict(enabled: true)
        XCTAssertEqual(check.status, .passed)
        XCTAssertTrue(check.detail.contains("tunnel: no report yet"), check.detail)

        try report(.up, "tunnel up: https://abc123.relay.example reaches this Mac")
        check = verdict(enabled: true)
        XCTAssertEqual(check.status, .passed)
        XCTAssertTrue(check.detail.contains("tunnel: tunnel up: https://abc123.relay.example reaches this Mac (42 s ago)"),
                      check.detail)
        // A serve that runs with --relay given by hand is seen by its report, whatever the settings say.
        XCTAssertTrue(verdict(enabled: false).detail.contains("tunnel: tunnel up"))
        try report(.stopped, "tunnel stopped", pid: Int32.max - 1)
        XCTAssertTrue(verdict(enabled: false).detail.contains("serve does not use it"),
                      "a report left by a serve that is gone turns nothing on")
    }

    func testATunnelThatWaitsWarnsAndOneThatStoppedFails() throws {
        try enrol(with: try store.createKey(.active))
        try report(.waiting, "tunnel down: no answer; next attempt in 8 s")
        var check = verdict(enabled: true)
        XCTAssertEqual(check.status, .warned)
        XCTAssertTrue(check.detail.contains("next attempt in 8 s"), check.detail)

        try report(.stopped, "tunnel stopped: the relay's operator revoked this Mac (DEVICE_REVOKED)")
        check = verdict(enabled: true)
        XCTAssertEqual(check.status, .failed)
        XCTAssertTrue(check.detail.contains("DEVICE_REVOKED"), check.detail)
        XCTAssertNotNil(check.fixHint)
    }

    func testATunnelInTheCertificateBackOffWarnsAndNamesTheCAFile() throws {
        try enrol(with: try store.createKey(.active))
        try report(.certificateBackOff, certificateBackOffLine)
        let check = verdict(enabled: true)
        XCTAssertEqual(check.status, .warned)
        XCTAssertTrue(check.detail.contains("certificate back-off"), check.detail)
        XCTAssertTrue(check.detail.contains("an attempt is made every 150 to 300 s until it validates (42 s ago)"),
                      check.detail)
        XCTAssertTrue(check.fixHint?.contains("--relay-ca-file") ?? false)
        XCTAssertTrue(check.fixHint?.contains("recovers by itself") ?? false)
    }

    func testACertificateBackOffLeftByAServeThatIsGoneDoesNotSayItKeepsTrying() throws {
        try enrol(with: try store.createKey(.active))
        // No process has this id: nothing is trying any more.
        try report(.certificateBackOff, certificateBackOffLine, pid: Int32.max - 1)
        let check = verdict(enabled: true)
        XCTAssertEqual(check.status, .warned)
        XCTAssertTrue(check.detail.hasSuffix("tunnel: tunnel down, certificate back-off: the relay's certificate did not "
            + "validate (expired) (42 s ago; the serve that held it no longer runs, and no attempt is made)"),
                      check.detail)
        for claim in ["an attempt is made every", "150", "until it validates", "nothing is sent"] {
            XCTAssertFalse(check.detail.contains(claim), check.detail)
            XCTAssertFalse(RelayTunnelState.statusLine(in: directory, now: now).contains(claim))
        }
        XCTAssertEqual(RelayTunnelState.statusLine(in: directory, now: now),
                       "Tunnel: tunnel down, certificate back-off: the relay's certificate did not validate (expired) "
                           + "(42 s ago; the serve that held it no longer runs, and no attempt is made)")
        XCTAssertEqual(check.fixHint, "The tunnel is down. serve --relay reconnects by itself while it runs.")
        XCTAssertFalse(check.fixHint?.contains("keeps trying") ?? true)
    }

    func testAnUpReportLeftByAServeThatIsGoneWarns() throws {
        try enrol(with: try store.createKey(.active))
        // No process has this id: the report says what the tunnel last did, not what it does.
        try report(.up, "tunnel up", pid: Int32.max - 1)
        let check = verdict(enabled: true)
        XCTAssertEqual(check.status, .warned)
        XCTAssertTrue(check.detail.contains("the serve that held it no longer runs"), check.detail)
    }

    func testAMacWithoutASecureEnclaveIsToldItCannotPair() {
        let withoutEnclave = InMemoryKeyStore(canCreateKeys: false)
        let message = "Relay pairing needs a Mac with Apple silicon or a T2 chip, the same Macs iPhone Mirroring needs."
        var check = verdict(enabled: false, keyStore: withoutEnclave)
        XCTAssertEqual(check.status, .passed, "a relay nobody asked for is no failure")
        XCTAssertEqual(check.detail, "off: " + message)
        check = verdict(enabled: true, keyStore: withoutEnclave)
        XCTAssertEqual(check.status, .failed)
        XCTAssertEqual(check.detail, message)
    }

    func testASoftwareKeyAnOlderVersionMadeWarnsAndAsksToPairAgain() throws {
        let files = RelayKeyFiles(directory: directory)
        let legacy = try legacySoftwareDeviceKey()
        try files.write(legacy.storedForm, to: .active)
        try enrol(with: legacy)
        try report(.up, "tunnel up: https://abc123.relay.example reaches this Mac")
        // A Mac with a Secure Enclave can pair again, and is told how.
        let withEnclave = RelayDeviceKeyStore(item: files, makeKey: { try legacySoftwareDeviceKey() })
        var check = verdict(enabled: true, keyStore: withEnclave)
        XCTAssertEqual(check.status, .warned, "the tunnel keeps working, and doctor says what to do")
        XCTAssertTrue(check.detail.contains("device key present (private file)"), check.detail)
        XCTAssertTrue(check.detail.contains("tunnel: tunnel up"), check.detail)
        XCTAssertEqual(check.fixHint, "This Mac's relay device key is not in the Secure Enclave: pair again with "
                       + "`mirroir-mcp relay enroll --relay https://tunnel.relay.example --new-key`.")
        XCTAssertEqual(withEnclave.keyReplacementAdvice(relayURL: "https://tunnel.relay.example"), check.fixHint)
        // A Mac without one cannot pair again: it is told why instead.
        let withoutEnclave = RelayDeviceKeyStore(item: files, makeKey: nil)
        check = verdict(enabled: true, keyStore: withoutEnclave)
        XCTAssertEqual(check.status, .warned)
        XCTAssertEqual(check.fixHint, "Relay pairing needs a Mac with Apple silicon or a T2 chip, "
                       + "the same Macs iPhone Mirroring needs.")
        XCTAssertEqual(withoutEnclave.keyReplacementAdvice(relayURL: "https://tunnel.relay.example"), check.fixHint)
        // serve still finds the key it enrolled with.
        XCTAssertNotNil(try withoutEnclave.enrolledKey(thumbprint: RelayTunnelSignature.thumbprintText(of: legacy)))
    }

    func testAMissingKeyOrAnotherKeyFailsWithTheFix() throws {
        let key = try store.createKey(.active)
        try enrol(with: key)
        try store.deleteKey(.active)
        var check = verdict(enabled: true)
        XCTAssertEqual(check.status, .failed)
        XCTAssertTrue(check.detail.contains("device key missing"), check.detail)
        XCTAssertTrue(check.fixHint?.contains("--new-key") ?? false)

        _ = try store.createKey(.active)
        check = verdict(enabled: false)
        XCTAssertEqual(check.status, .failed, "an enrolment whose key is gone fails even when serve does not use it")
        XCTAssertTrue(check.detail.contains("not the one that enrolled"), check.detail)

        // The check is read-only: a new key that waits is not moved by it.
        _ = try store.createKey(.candidate)
        _ = verdict(enabled: true)
        XCTAssertNotNil(try store.existingKey(.candidate))
    }

    func testTheInstalledAgentsArgumentsSayWhetherItHoldsTheTunnel() throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let plist = directory + "/agent.plist"
        let config = try InstallAgentCommand.parseArguments(
            ["--public-url", "https://abc123.relay.example", "--relay", "--relay-ca-file", "/ca/root.pem"])
        XCTAssertEqual(config.relay, RelayServe.Options(caFile: "/ca/root.pem"))
        let job = InstallAgentCommand.plist(executable: "/x/mirroir-mcp", port: 8765, logPath: "/x/log",
                                            publicMode: config.publicMode, relay: config.relay)
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: plist))
        XCTAssertTrue(DoctorRelayCheck.agentHoldsTunnel(plistPath: plist))
        XCTAssertFalse(DoctorRelayCheck.agentHoldsTunnel(plistPath: directory + "/none.plist"))
    }
}
