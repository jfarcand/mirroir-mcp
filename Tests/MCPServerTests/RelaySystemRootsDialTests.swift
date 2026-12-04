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
// ABOUTME: Fakes of the relay tunnel's boundaries for driver tests: a scripted relay transport, a local target and a manual clock.
// ABOUTME: Fakes, because a test must control time and the peer's exact frames to reproduce a GOAWAY, a lost READY or a backoff.

// ABOUTME: Tests of the dials a relay fails on the system-roots path, over real TLS on loopback and with the system's timers.
// ABOUTME: An enrolment ends by itself after ordinary failed dials, and a refused certificate is reported with the reason it was refused for.

import XCTest
@testable import mirroir_mcp

final class RelaySystemRootsDialTests: XCTestCase {

    private var servers: [RelayLoopbackServer] = []
    private var client: RelayTunnelClient?

    override func tearDown() {
        client?.stop()
        servers.forEach { $0.stop() }
        servers = []
        client = nil
    }

    /// The shipped transport with no anchor beside the system roots, and the system's own timers.
    private func setup(_ server: RelayLoopbackServer,
                       random: @escaping @Sendable (ClosedRange<TimeInterval>) -> TimeInterval) throws -> RelayTunnelSetup {
        servers.append(server)
        return RelayTunnelSetup(
            endpoint: try RelayEndpoint(server.url), key: InMemoryDeviceKey(),
            dependencies: .init(dialer: try RelayWebSocketDialer(trustedCAFile: nil),
                                localTarget: LoopbackLocalTarget(port: 1), scheduler: RelaySystemScheduler()),
            proxyHeader: false, random: random)
    }

    /// How an enrolment with `setup` fails; nil when it has not ended within `timeout` seconds.
    private func enrolmentFailure(_ setup: RelayTunnelSetup, timeout: TimeInterval) -> RelayEnroller.Failure? {
        let finished = expectation(description: "enrolment finished")
        let failure = Collected<RelayEnroller.Failure?>()
        DispatchQueue.global().async {
            do {
                _ = try RelayEnroller.enrol(token: TestRelay.token, setup: setup)
                failure.add(nil)
            } catch {
                failure.add(error as? RelayEnroller.Failure)
            }
            finished.fulfill()
        }
        guard XCTWaiter().wait(for: [finished], timeout: timeout) == .completed else { return nil }
        return failure.values.first.flatMap { $0 }
    }

    /// Why the system refuses `server`'s chain for `localhost` when no anchor is added to its roots.
    private func systemRootsRefusal(of server: RelayLoopbackServer) throws -> String {
        let chain = try TLSIdentityLoader.parseCertificates(try server.certificates.text("fullchain.pem"))
        var made: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(chain as CFArray, SecPolicyCreateSSL(true, "localhost" as CFString),
                                                      &made), errSecSuccess)
        var failure: CFError?
        XCTAssertFalse(SecTrustEvaluateWithError(try XCTUnwrap(made), &failure), "the fixture chain validates")
        return CFErrorCopyDescription(try XCTUnwrap(failure)) as String
    }

    // MARK: - Ordinary failed dials

    func testAnEnrolmentWhoseDialsFailEndsByItselfOnTheSystemsTimers() throws {
        // A relay limited to TLS 1.2 fails every dial before any certificate is seen.
        let setup = try setup(try RelayLoopbackServer(maximumTLS: .TLSv12)) { _ in Self.shortWait }
        guard let failure = enrolmentFailure(setup, timeout: 60) else {
            return XCTFail("the enrolment never ended: a wait between two attempts did not elapse")
        }
        guard case .gaveUp(.transport(.connectFailed)) = failure else {
            return XCTFail("failed dials must use up the attempts, not end as \(failure)")
        }
    }

    /// Seconds between two attempts of an enrolment in these tests.
    private static let shortWait: TimeInterval = 0.02

    func testATimerOfTheSystemRunsWhileItIsHeldAndNotOnceItIsLetGo() {
        let ran = expectation(description: "the held timer ran")
        let held = RelaySystemScheduler().schedule(after: Self.shortWait) { ran.fulfill() }
        let dropped = expectation(description: "a timer nobody holds ran")
        dropped.isInverted = true
        _ = RelaySystemScheduler().schedule(after: Self.shortWait) { dropped.fulfill() }
        wait(for: [ran, dropped], timeout: 1)
        held.cancel()
    }

    // MARK: - A certificate the system roots refuse

    func testAnEnrolmentFailsAtOnceWithTheReasonTheSystemRootsRefuseTheCertificateFor() throws {
        for kind in [RelayLoopbackServer.Certificate.valid, .expired, .forAnotherName] {
            let server = try RelayLoopbackServer(certificate: kind)
            let setup = try setup(server) { _ in Self.shortWait }
            let reason = try systemRootsRefusal(of: server)
            XCTAssertEqual(enrolmentFailure(setup, timeout: 30), .stopped(.certificateInvalid(reason)), "\(kind)")
            XCTAssertEqual(server.offeredSubprotocols.count, 0, "\(kind): no upgrade was sent")
            XCTAssertTrue(server.connections.allSatisfy { $0.frames.isEmpty }, "\(kind): no frame was sent")
        }
    }

    func testARunningConnectorStartsTheCertificateBackOffWithTheReasonTheSystemRootsGive() throws {
        let server = try RelayLoopbackServer()
        let statuses = Collected<RelayTunnelClient.Status>()
        // The wait of the certificate back-off is minutes long: the connector is stopped at its first report.
        let client = RelayTunnelClient(setup: try setup(server) { $0.upperBound }) { statuses.add($0) }
        self.client = client
        let reason = try systemRootsRefusal(of: server)
        client.start()
        let deadline = Date().addingTimeInterval(30)
        while statuses.values.count < 2, Date() < deadline { usleep(10_000) }
        XCTAssertEqual(Array(statuses.values.prefix(2)), [.connecting, .certificateBackOff(detail: reason)])
        XCTAssertEqual(server.offeredSubprotocols.count, 0, "no upgrade was sent")
    }
}
