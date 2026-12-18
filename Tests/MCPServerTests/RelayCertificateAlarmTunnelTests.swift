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
// ABOUTME: Tests that a certificate alarm raised while serve holds a live tunnel closes it for good: GOAWAY sent, no
// ABOUTME: later dial, the alarm recorded as the reason status and doctor show, and one notification.

import XCTest
@testable import mirroir_mcp

final class RelayCertificateAlarmTunnelTests: XCTestCase {

    private var directory = ""

    override func setUp() {
        directory = NSTemporaryDirectory() + "relay-alarm-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    /// A tunnel up through the in-test relay, after an enrolment, as `serve --relay` holds it.
    private func liveTunnel(dialer: FakeRelayDialer) throws -> (RelayServe, RelayEnrolment) {
        let relay = EnrolmentRelay()
        let keyStore = InMemoryKeyStore()
        dialer.onDial = { transport, _ in
            transport.onFrame = { frame, transport in relay.handle(frame, transport) }
            DispatchQueue.global().async { transport.deliver(.opened) }
        }
        var environment = RelayCommand.Environment()
        environment.directory = directory
        environment.keyStore = keyStore
        environment.variables = [:]
        environment.readLine = { nil }
        environment.dialer = { _ in dialer }
        environment.scheduler = ManualScheduler(immediate: true)
        _ = try RelayCommand.perform(
            .enrol(.init(endpoint: try RelayEndpoint("https://\(TestRelay.hostname)"),
                         token: .argument(String(decoding: TestRelay.token, as: UTF8.self)), caFile: nil,
                         newKey: false)),
            environment: environment)
        let enrolment = try XCTUnwrap(try RelayEnrolmentStore.load(from: directory))
        let prepared = RelayServe.Prepared(endpoint: try RelayEndpoint(enrolment.relayURL), enrolment: enrolment,
                                           key: try XCTUnwrap(keyStore.current), dialer: dialer)
        let serve = RelayServe.start(prepared, routes: RelayStreamRoutes(publicListener: 9), directory: directory,
                                     notifier: KeptNotifications())
        let deadline = Date().addingTimeInterval(10)
        while RelayTunnelState.load(from: directory)?.phase != .up, Date() < deadline { usleep(1_000) }
        XCTAssertEqual(RelayTunnelState.load(from: directory)?.phase, .up)
        return (serve, enrolment)
    }

    func testAnAlarmClosesALiveTunnelForGoodAndSaysWhy() throws {
        let dialer = FakeRelayDialer()
        let (serve, enrolment) = try liveTunnel(dialer: dialer)
        let dialled = dialer.transports.count
        let notifier = KeptNotifications()
        let alarm = CertificateAlarm(CertificateWatchPolicyTests.issuance(names: [enrolment.deviceHostname]),
                                     detectedAt: Date())
        RelayCertificateWatchStartup.raise([alarm], hostname: enrolment.deviceHostname, tunnel: serve,
                                           directory: directory, notifier: notifier)
        let state = try XCTUnwrap(RelayTunnelState.load(from: directory))
        XCTAssertEqual(state.phase, .stopped)
        XCTAssertEqual(state.detail, CertificateWatchReport.tunnelLine(hostname: enrolment.deviceHostname))
        XCTAssertEqual(notifier.titles.count, 1)
        let transport = try XCTUnwrap(dialer.transports.last)
        XCTAssertEqual(transport.sent.last, goaway(.noError))
        XCTAssertTrue(transport.isClosed)
        // Nothing dials again: the tunnel stays closed.
        usleep(200_000)
        XCTAssertEqual(dialer.transports.count, dialled)
    }

    func testAnAlarmWithNoTunnelRunningStillRecordsWhy() throws {
        let notifier = KeptNotifications()
        let hostname = CertificateWatchPolicyTests.hostname
        RelayCertificateWatchStartup.raise([CertificateAlarm(CertificateWatchPolicyTests.issuance(), detectedAt: Date())],
                                           hostname: hostname, tunnel: nil, directory: directory, notifier: notifier)
        let state = try XCTUnwrap(RelayTunnelState.load(from: directory))
        XCTAssertEqual(state.phase, .stopped)
        XCTAssertEqual(state.detail, CertificateWatchReport.tunnelLine(hostname: hostname))
        XCTAssertEqual(notifier.titles.count, 1)
    }
}
