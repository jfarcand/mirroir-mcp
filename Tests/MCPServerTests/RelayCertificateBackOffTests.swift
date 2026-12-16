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
// ABOUTME: The certificate back-off of a running connector: waits of 150 to 300 s without end, reported once at each end, nothing sent.
// ABOUTME: Fakes and an injected clock for the schedule; real TLS on loopback for a relay whose certificate becomes trusted.

import Security
import XCTest
@testable import mirroir_mcp

final class RelayCertificateBackOffTests: XCTestCase {

    private let dialer = FakeRelayDialer()
    private let key = InMemoryDeviceKey()
    private var relay = TestRelay()
    private var servers: [RelayLoopbackServer] = []
    private var client: RelayTunnelClient?
    private let refused = RelayTransportEvent.ended(.certificateInvalid("expired"))
    private let longest = RelayReconnectPolicy.certificateBackOffMaxDelay

    override func tearDown() {
        client?.stop()
        servers.forEach { $0.stop() }
        servers = []
        client = nil
    }

    private func setup(scheduler: ManualScheduler,
                       random: @escaping @Sendable (ClosedRange<TimeInterval>) -> TimeInterval = { $0.upperBound })
        throws -> RelayTunnelSetup {
        RelayTunnelSetup(endpoint: try RelayEndpoint("https://\(TestRelay.hostname)"), key: key,
                         dependencies: .init(dialer: dialer, localTarget: FakeLocalTarget(), scheduler: scheduler),
                         proxyHeader: false, random: random)
    }

    private func start(_ scheduler: ManualScheduler,
                       random: @escaping @Sendable (ClosedRange<TimeInterval>) -> TimeInterval = { $0.upperBound })
        throws -> (RelayTunnelClient, Collected<RelayTunnelClient.Status>) {
        let statuses = Collected<RelayTunnelClient.Status>()
        let client = RelayTunnelClient(setup: try setup(scheduler: scheduler, random: random)) { statuses.add($0) }
        self.client = client
        client.start()
        settle(client)
        return (client, statuses)
    }

    /// The transport of dial number `index`; a dial that never happened fails the test.
    private func dialled(_ index: Int) throws -> FakeRelayTransport {
        try XCTUnwrap(dialer.transports.dropFirst(index).first, "dial \(index) was not made")
    }

    /// Let the client's queue run everything queued so far, several hops deep.
    private func settle(_ client: RelayTunnelClient) {
        for _ in 0..<6 {
            let done = DispatchSemaphore(value: 0)
            client.afterPending { done.signal() }
            XCTAssertEqual(done.wait(timeout: .now() + 5), .success, "the client's queue is stuck")
        }
    }

    /// Play the relay's side of the handshake on `transport`.
    private func handshake(_ transport: FakeRelayTransport, client: RelayTunnelClient) throws {
        relay.enrolled.insert(try XCTUnwrap(RelayTunnelSignature.thumbprint(publicKey: key.publicKey)))
        transport.deliver(.opened)
        settle(client)
        guard case .hello(let hello)? = transport.sent.first else { return XCTFail("no HELLO: \(transport.sent)") }
        transport.deliver(relay.challenge)
        settle(client)
        guard case .auth(let auth)? = transport.sent.dropFirst().first else { return XCTFail("no AUTH") }
        transport.deliver(relay.answer(hello: hello, auth: auth))
        settle(client)
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 15, _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { usleep(10_000) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)", file: file, line: line)
    }

    // MARK: - The schedule and its two reports

    func testRefusedCertificatesAreReportedOnceAndRetriedWithoutEndThenTheTunnelComesUp() throws {
        let scheduler = ManualScheduler()
        let ranges = Collected<ClosedRange<TimeInterval>>()
        let (client, statuses) = try start(scheduler) { range in
            ranges.add(range)
            return range.upperBound
        }
        let attempts = 10
        for attempt in 0..<attempts {
            XCTAssertEqual(dialer.transports.count, attempt + 1)
            try dialled(attempt).deliver(refused)
            settle(client)
            XCTAssertEqual(dialer.transports.count, attempt + 1, "not before the wait")
            XCTAssertEqual(scheduler.delays, [longest], "one wait, of the draw")
            scheduler.fire(delay: longest)
            settle(client)
        }
        XCTAssertEqual(statuses.values, [.connecting, .certificateBackOff(detail: "expired")],
                       "one report for \(attempts) attempts")
        XCTAssertEqual(ranges.values, Array(repeating: 150...300, count: attempts))
        XCTAssertTrue(dialer.transports.prefix(attempts).allSatisfy { $0.sent.isEmpty },
                      "nothing is sent to a relay whose certificate did not validate")

        try handshake(try dialled(attempts), client: client)
        XCTAssertEqual(Array(statuses.values.dropFirst(2)), [.certificateBackOffEnded, .ready(relay.limits)])

        // The certificate waits counted no failed attempt: the next loss backs off from one second.
        try dialled(attempts).deliver(.ended(.lost))
        settle(client)
        XCTAssertEqual(statuses.values.last, .waiting(delay: 1, after: .transport(.lost)))
        scheduler.fire(delay: 1)
        settle(client)
        try dialled(attempts + 1).deliver(.ended(.certificateInvalid("wrong name")))
        settle(client)
        XCTAssertEqual(Array(statuses.values.suffix(2)), [.connecting, .certificateBackOff(detail: "wrong name")],
                       "a later refusal is a new back-off, reported again")
    }

    func testAnAttemptThatEndsOtherwiseEndsTheCertificateBackOff() throws {
        let scheduler = ManualScheduler()
        let (client, statuses) = try start(scheduler)
        try dialled(0).deliver(refused)
        settle(client)
        scheduler.fire(delay: longest)
        settle(client)
        try dialled(1).deliver(.ended(.connectFailed("refused")))
        settle(client)
        XCTAssertEqual(statuses.values, [
            .connecting, .certificateBackOff(detail: "expired"), .certificateBackOffEnded,
            .waiting(delay: 1, after: .transport(.connectFailed("refused"))),
        ])
    }

    func testStopDuringTheCertificateBackOffReportsItsEndAndCancelsTheNextAttempt() throws {
        let scheduler = ManualScheduler()
        let (client, statuses) = try start(scheduler)
        try dialled(0).deliver(refused)
        settle(client)
        client.stop()
        settle(client)
        XCTAssertEqual(Array(statuses.values.suffix(2)), [.certificateBackOffEnded, .stopped(.shutdown)])
        scheduler.fire(delay: longest)
        settle(client)
        XCTAssertEqual(dialer.transports.count, 1, "the scheduled attempt was cancelled")
    }

    func testCausesThatStopStillStopARunningConnector() throws {
        let scheduler = ManualScheduler()
        let (client, statuses) = try start(scheduler)
        try handshake(try dialled(0), client: client)
        try dialled(0).deliver(goaway(.deviceRevoked))
        settle(client)
        XCTAssertEqual(statuses.values.last, .stopped(.deviceRevoked))
        XCTAssertEqual(dialer.transports.count, 1)
    }

    // MARK: - What is in the class, and what is not

    func testOnlyAFailureOfTheRelaysOwnCertificateIsInTheClass() {
        func end(_ code: Int, domain: String = NSURLErrorDomain) -> RelayTransportEnd {
            RelayWebSocketTransport.end(ofFailedDial: NSError(domain: domain, code: code,
                                                              userInfo: [NSLocalizedDescriptionKey: "detail"]))
        }
        for code in [NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
                     NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid] {
            XCTAssertEqual(end(code), .certificateInvalid("detail"), "\(code)")
        }
        for code in [NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired] {
            XCTAssertEqual(end(code), .connectFailed("a client certificate was asked for or rejected: detail"), "\(code)")
        }
        // A reset, a timeout and a TLS failure that is not about the relay's certificate are ordinary failures.
        for code in [NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut, NSURLErrorSecureConnectionFailed,
                     NSURLErrorCannotConnectToHost, NSURLErrorCancelled] {
            XCTAssertEqual(end(code), .connectFailed("detail"), "\(code)")
        }
        XCTAssertEqual(end(NSURLErrorServerCertificateUntrusted, domain: NSPOSIXErrorDomain), .connectFailed("detail"),
                       "the codes mean a certificate in the URL loading domain alone")
    }

    /// How the transport ends a dial that macOS failed with a client certificate error.
    private func clientCertificateEnd(_ code: Int) -> RelayTransportEnd {
        RelayWebSocketTransport.end(ofFailedDial: NSError(domain: NSURLErrorDomain, code: code,
                                                          userInfo: [NSLocalizedDescriptionKey: "detail"]))
    }

    func testAClientCertificateAskedForOrRejectedBacksOffAsAnyFailedDial() throws {
        for code in [NSURLErrorClientCertificateRequired, NSURLErrorClientCertificateRejected] {
            let end = clientCertificateEnd(code)
            var backoff = RelayReconnectPolicy.Backoff()
            for ceiling in [1.0, 2.0, 4.0] {
                XCTAssertEqual(RelayReconnectPolicy.decide(after: .transport(end), readyFor: nil, backoff: &backoff,
                                                           random: { $0.upperBound }),
                               .reconnect(after: ceiling), "\(code)")
            }
        }
        let end = clientCertificateEnd(NSURLErrorClientCertificateRequired)
        let scheduler = ManualScheduler()
        let (client, statuses) = try start(scheduler)
        try dialled(0).deliver(.ended(end))
        settle(client)
        let waiting = RelayTunnelClient.Status.waiting(delay: RelayReconnectPolicy.baseDelay, after: .transport(end))
        XCTAssertEqual(statuses.values, [.connecting, waiting])
        XCTAssertEqual(scheduler.delays, [RelayReconnectPolicy.baseDelay], "the next attempt is scheduled")
        let line = RelayServe.describe(waiting, relay: "https://tunnel.relay.example", expectedHostname: "a.relay.example")
        XCTAssertEqual(line, "tunnel down (could not connect: a client certificate was asked for or rejected: detail); "
            + "next attempt in 1.0 s")
        XCTAssertFalse(line.contains("did not validate"), "it is not a failure of the relay's certificate")
        XCTAssertEqual(RelayTunnelState.phase(of: waiting), .waiting)
        scheduler.fire(delay: RelayReconnectPolicy.baseDelay)
        settle(client)
        XCTAssertEqual(dialer.transports.count, 2, "the attempt is made")
    }

    func testAClientCertificateAskedForDuringTheCertificateBackOffEndsItAndBacksOff() throws {
        let end = clientCertificateEnd(NSURLErrorClientCertificateRejected)
        let scheduler = ManualScheduler()
        let (client, statuses) = try start(scheduler)
        try dialled(0).deliver(refused)
        settle(client)
        scheduler.fire(delay: longest)
        settle(client)
        try dialled(1).deliver(.ended(end))
        settle(client)
        XCTAssertEqual(Array(statuses.values.suffix(2)),
                       [.certificateBackOffEnded, .waiting(delay: RelayReconnectPolicy.baseDelay, after: .transport(end))])
        XCTAssertEqual(scheduler.delays, [RelayReconnectPolicy.baseDelay], "the ordinary delay, not the certificate's")
    }

    // MARK: - Enrolment

    func testAnEnrolmentFailsAtOnceOnARefusedCertificate() throws {
        let scheduler = ManualScheduler()
        dialer.onDial = { [refused] transport, _ in DispatchQueue.global().async { transport.deliver(refused) } }
        let setup = try setup(scheduler: scheduler)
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
        wait(for: [finished], timeout: 20)
        XCTAssertEqual(failure.values, [.stopped(.certificateInvalid("expired"))])
        XCTAssertEqual(failure.values.first??.errorDescription,
                       "The enrolment stopped: the relay's certificate did not validate (expired).")
        XCTAssertEqual(dialer.transports.count, 1, "one dial, and no other")
        XCTAssertEqual(scheduler.delays, [], "no wait is scheduled")
        XCTAssertEqual(try dialled(0).sent, [], "the token never left")
    }

    // MARK: - The log, tunnel-state.json and `relay status`

    func testTheLogLinesOfTheCertificateBackOff() {
        func line(_ status: RelayTunnelClient.Status) -> String {
            RelayServe.describe(status, relay: "https://tunnel.relay.example", expectedHostname: "a.relay.example")
        }
        XCTAssertEqual(line(.certificateBackOff(detail: "expired")),
                       "tunnel down, certificate back-off: the relay's certificate did not validate (expired); "
                           + "nothing is sent to it, and an attempt is made every 150 to 300 s until it validates")
        XCTAssertEqual(line(.certificateBackOffEnded), "certificate back-off over")
        XCTAssertEqual(RelayTunnelState.phase(of: .certificateBackOff(detail: "expired")), .certificateBackOff)
        XCTAssertEqual(RelayTunnelState.phase(of: .certificateBackOffEnded), .connecting)
        XCTAssertEqual(RelayTunnelState.Phase.certificateBackOff.rawValue, "certificateBackOff")
    }

    func testServeRecordsTheCertificateBackOffForRelayStatus() throws {
        let directory = NSTemporaryDirectory() + "relay-certificate-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: directory) }
        dialer.onDial = { [refused] transport, _ in DispatchQueue.global().async { transport.deliver(refused) } }
        let enrolment = RelayEnrolment(relayURL: "https://\(TestRelay.hostname)", deviceHostname: TestRelay.deviceHostname,
                                       trustedCAFile: nil, keyThumbprint: RelayTunnelSignature.thumbprintText(of: key),
                                       enrolledAt: Date())
        let prepared = RelayServe.Prepared(endpoint: try RelayEndpoint(enrolment.relayURL), enrolment: enrolment,
                                           key: key, dialer: dialer)
        // No stream is opened, so the local port is never dialled; the wait of minutes is cancelled by the stop.
        let serve = RelayServe.start(prepared, routes: RelayStreamRoutes(publicListener: 9), directory: directory)
        waitUntil("the certificate back-off report") {
            RelayTunnelState.load(from: directory)?.phase == .certificateBackOff
        }
        let state = try XCTUnwrap(RelayTunnelState.load(from: directory))
        XCTAssertTrue(state.detail.hasPrefix("tunnel down, certificate back-off"), state.detail)
        XCTAssertTrue(RelayTunnelState.statusLine(in: directory, now: state.at.addingTimeInterval(200))
            .hasPrefix("Tunnel: tunnel down, certificate back-off: the relay's certificate did not validate (expired)"))
        XCTAssertTrue(serve.stop(waitingUpTo: 10), "the tunnel did not stop")
        XCTAssertEqual(RelayTunnelState.load(from: directory)?.phase, .stopped)
        XCTAssertEqual(dialer.transports.count, 1)
    }

    // MARK: - Real TLS

    /// What a connector reports after `connecting` when it dials `server` with the shipped transport.
    /// No wait before a next attempt is slept: the connector is stopped at its first report.
    private func firstEnd(_ server: RelayLoopbackServer, trustTestRoot: Bool) throws -> RelayTunnelClient.Status {
        servers.append(server)
        let statuses = Collected<RelayTunnelClient.Status>()
        let setup = RelayTunnelSetup(
            endpoint: try RelayEndpoint(server.url), key: key,
            dependencies: .init(dialer: try RelayWebSocketDialer(trustedCAFile: trustTestRoot ? server.rootFile : nil),
                                localTarget: LoopbackLocalTarget(port: 1),
                                scheduler: HoldingScheduler(heldFrom: RelayReconnectPolicy.baseDelay)),
            proxyHeader: false, random: { $0.upperBound })
        let client = RelayTunnelClient(setup: setup) { statuses.add($0) }
        self.client = client
        client.start()
        waitUntil("the first attempt to end") { statuses.values.count >= 2 }
        client.stop()
        return try XCTUnwrap(statuses.values.dropFirst().first)
    }

    /// A relay certificate of `kind` starts the certificate back-off and receives nothing, both
    /// when the connector's own evaluation refuses it (its root is trusted, so `kind` is the
    /// one fault) and when URLSession's does (its root is unknown as well).
    private func assertCertificateBackOff(for kind: RelayLoopbackServer.Certificate,
                                          file: StaticString = #filePath, line: UInt = #line) throws {
        for trustTestRoot in [true, false] {
            let server = try RelayLoopbackServer(certificate: kind)
            guard case .certificateBackOff(let detail) = try firstEnd(server, trustTestRoot: trustTestRoot) else {
                return XCTFail("\(kind), root trusted: \(trustTestRoot): no certificate back-off", file: file, line: line)
            }
            XCTAssertFalse(detail.isEmpty, file: file, line: line)
            XCTAssertEqual(server.offeredSubprotocols.count, 0, "no upgrade was sent", file: file, line: line)
            XCTAssertTrue(server.connections.allSatisfy { $0.frames.isEmpty }, "no frame was sent", file: file, line: line)
        }
    }

    func testAnExpiredCertificateStartsTheCertificateBackOffAndSendsNothing() throws {
        try assertCertificateBackOff(for: .expired)
    }

    func testACertificateForAnotherNameStartsTheCertificateBackOffAndSendsNothing() throws {
        try assertCertificateBackOff(for: .forAnotherName)
    }

    func testTheFixtureCertificatesFailForTheOneReasonTheyAreNamedFor() throws {
        let expected: [(RelayLoopbackServer.Certificate, OSStatus)] = [
            (.expired, errSecCertificateExpired), (.forAnotherName, errSecHostNameMismatch),
        ]
        for (kind, status) in expected {
            let server = try RelayLoopbackServer(certificate: kind)
            servers.append(server)
            let chain = try TLSIdentityLoader.parseCertificates(try server.certificates.text("fullchain.pem"))
            let root = try TLSIdentityLoader.parseCertificates(try server.certificates.text("root.pem"))
            var made: SecTrust?
            XCTAssertEqual(SecTrustCreateWithCertificates(chain as CFArray, SecPolicyCreateSSL(true, "localhost" as CFString),
                                                          &made), errSecSuccess)
            let trust = try XCTUnwrap(made)
            SecTrustSetAnchorCertificates(trust, root as CFArray)
            var failure: CFError?
            XCTAssertFalse(SecTrustEvaluateWithError(trust, &failure), "\(kind) validates")
            XCTAssertEqual(failure.map { CFErrorGetCode($0) }, CFIndex(status), "\(kind)")
        }
    }

    func testARelayThatRequiresAClientCertificateIsNotInTheCertificateBackOff() throws {
        let server = try RelayLoopbackServer(requiresClientCertificate: true)
        let end = try firstEnd(server, trustTestRoot: true)
        switch end {
        case .waiting(_, after: .transport(.connectFailed)):
            break
        default:
            XCTFail("a demand for a client certificate is an ordinary failure, not \(end)")
        }
        XCTAssertTrue(server.connections.allSatisfy { $0.frames.isEmpty }, "no frame was sent")
    }

    func testARelayThatPresentsATrustedCertificateLaterIsReachedWithoutTheOperator() throws {
        let handshaker = RelayLoopbackTunnelTests.Handshaker(enrolled: key)
        // Two listeners play one relay: its certificate first comes from a root the connector does not trust.
        let untrusted = try RelayLoopbackServer()
        servers.append(untrusted)
        let trusted = try RelayLoopbackServer { connection in
            connection.onFrame = { frame, connection in handshaker.handle(frame, connection) }
        }
        servers.append(trusted)
        let dialer = RedirectingDialer(try RelayWebSocketDialer(trustedCAFile: trusted.rootFile))
        let scheduler = HoldingScheduler(heldFrom: RelayReconnectPolicy.certificateBackOffDelays.lowerBound)
        let statuses = Collected<RelayTunnelClient.Status>()
        let setup = RelayTunnelSetup(
            endpoint: try RelayEndpoint(untrusted.url), key: key,
            dependencies: .init(dialer: dialer, localTarget: LoopbackLocalTarget(port: 1), scheduler: scheduler),
            proxyHeader: false, random: { $0.lowerBound })
        let client = RelayTunnelClient(setup: setup) { statuses.add($0) }
        self.client = client
        client.start()

        let refusals = 3
        for attempt in 1...refusals {
            waitUntil("the wait after refusal \(attempt)") { scheduler.held.count == attempt }
            if attempt < refusals { scheduler.fireHeld() }
        }
        XCTAssertEqual(scheduler.held, Array(repeating: 150, count: refusals), "the injected waits, never slept")
        XCTAssertEqual(statuses.values.count, 2, "one report for \(refusals) refusals: \(statuses.values)")
        guard case .certificateBackOff(let detail)? = statuses.values.last else {
            return XCTFail("no certificate back-off: \(statuses.values)")
        }
        XCTAssertFalse(detail.isEmpty)
        XCTAssertEqual(untrusted.offeredSubprotocols.count, 0, "no upgrade reached the untrusted certificate")
        XCTAssertTrue(untrusted.connections.allSatisfy { $0.frames.isEmpty }, "and no frame")

        dialer.redirect(to: try RelayEndpoint(trusted.url))
        scheduler.fireHeld()
        waitUntil("READY") { statuses.values.last == .ready(handshaker.limits) }
        XCTAssertEqual(Array(statuses.values.dropFirst(2)), [.certificateBackOffEnded, .ready(handshaker.limits)])
        XCTAssertEqual(trusted.connections.first?.frames.first?.type, .hello)
        XCTAssertEqual(untrusted.offeredSubprotocols.count, 0)
    }
}
