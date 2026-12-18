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
// ABOUTME: End to end against a real Pebble: its validator dials the in-test relay, the tunnel carries the stream,
// ABOUTME: the ALPN router sends it to the challenge responder, Pebble validates it and issues a certificate.

import CryptoKit
import XCTest
@testable import mirroir_mcp

final class ACMEPebbleIssuanceTests: XCTestCase {

    /// The account keys of one test: in software, since CI's virtual Macs have no Secure Enclave.
    private let accountKeys = SoftwareAccountKeys()

    /// Everything between Pebble and the Mac: the in-test relay, the tunnel, the router and the responder.
    private struct Path {
        let hostname: String
        let pebble: PebbleHarness
        let relay: RelayLoopbackServer
        let clientSide: InTestRelayClientSide
        let tunnel: RelayTunnelClient
        let routes: RelayStreamRoutes
        let responder: ACMEChallengeResponder

        func stop() {
            responder.stop()
            tunnel.stop()
            relay.stop()
            clientSide.stop()
            pebble.stop()
            pebble.certificates.remove()
        }
    }

    private func makePath() throws -> Path {
        let hostname = try PebbleHarness.deviceHostname()
        let key = InMemoryDeviceKey()
        let control = InTestRelayControlSide(enrolled: key, deviceHostname: hostname)
        // The device name resolves to ::1 (see scripts/ci/install-pebble.sh), so the relay listens there.
        let clientSide = try InTestRelayClientSide(deviceHostname: hostname, host: "::1")
        let relay = try RelayLoopbackServer { connection in
            clientSide.attach(connection)
            connection.onFrame = { frame, connection in
                if !control.handle(frame, connection) { clientSide.handle(frame) }
            }
        }
        let routes = RelayStreamRoutes()
        let setup = RelayTunnelSetup(
            endpoint: try RelayEndpoint(relay.url), key: key,
            dependencies: .init(dialer: try RelayWebSocketDialer(trustedCAFile: relay.rootFile),
                                localTarget: RelayALPNRoutingTarget(routes: routes, relayed: RelayedPeers()),
                                scheduler: RelaySystemScheduler()),
            proxyHeader: true, random: { $0.upperBound })
        let tunnel = RelayTunnelClient(setup: setup) { _ in }
        tunnel.start()
        let deadline = Date().addingTimeInterval(15)
        while !control.isReady, Date() < deadline { usleep(10_000) }
        XCTAssertTrue(control.isReady, "the tunnel did not come up")
        let pebble = try PebbleHarness(tlsPort: clientSide.port)
        let responder = ACMEChallengeResponder(onPort: { routes.setChallenge($0) })
        return Path(hostname: hostname, pebble: pebble, relay: relay, clientSide: clientSide, tunnel: tunnel,
                    routes: routes, responder: responder)
    }

    private func client(_ path: Path, key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) throws -> ACMEClient {
        ACMEClient(directoryURL: path.pebble.directoryURL, accountKey: key,
                   transport: try ACMEURLSessionTransport(trustedCAFile: path.pebble.trustedCAFile))
    }

    func testPebbleValidatesTheChallengeThroughTheTunnelAndIssues() throws {
        let path = try makePath()
        defer { path.stop() }
        let client = try client(path)
        let session = ACMEOrderSession(log: { _ in })
        let issued: ACMEIssuance.Issued
        do {
            issued = try ACMEIssuance.run(.init(hostname: path.hostname, agreeToTerms: true, contact: nil, replaces: nil),
                                          client: client, responder: path.responder, session: session,
                                          recordKey: { _ in })
        } catch {
            XCTFail("issuance failed: \(error.localizedDescription)\nPebble log:\n\(path.pebble.log)")
            return
        }
        XCTAssertTrue(TLSListener.covers(issued.identity.leaf, host: path.hostname))
        XCTAssertGreaterThan(issued.notAfter, Date())
        XCTAssertEqual(session.snapshot.phase, .issued)
        // Pebble's own validator did the work, through the relay's port.
        let log = path.pebble.log
        XCTAssertTrue(log.contains("set VALID by completed challenge"), log)
        XCTAssertTrue(log.contains("Issued certificate serial"), log)
        // The validator's streams went through the in-test relay as TLS handshakes.
        XCTAssertEqual(path.clientSide.copied.fromClients.first, 0x16)
        // The responder is gone once the authorization is over: acme-tls/1 is refused again.
        XCTAssertNil(path.routes.challenge)
        // Pebble offers renewal information for what it issued.
        let certificateID = try XCTUnwrap(ACMECertificateID.of(issued.leaf))
        let window = try XCTUnwrap(try client.renewalInfo(certificateID: certificateID))
        XCTAssertLessThan(window.suggestedWindow.start, issued.notAfter)
        print("Pebble validation log:\n" + log.split(separator: "\n")
            .filter { $0.contains("validation") || $0.contains("VALID") || $0.contains("Issued") }
            .joined(separator: "\n"))
    }

    /// Lines a component logged, kept for the test to read.
    private final class LogLines: @unchecked Sendable {
        // @unchecked Sendable: `lines` is guarded by `lock`.
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    func testTheManagerInstallsTheCertificateThenWaitsForItsRenewal() throws {
        let path = try makePath()
        defer { path.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("acme-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let certificatePath = directory + "/tls/fullchain.pem"
        let keyPath = directory + "/tls/privkey.pem"
        let logged = LogLines()
        let manager = try ACMECertificateManager(
            hostname: path.hostname,
            options: .init(directoryURL: path.pebble.directoryURL.absoluteString, contact: "device@example.com",
                           caFile: path.pebble.trustedCAFile),
            certificatePath: certificatePath, keyPath: keyPath, stateDirectory: directory + "/acme",
            accountKeys: accountKeys,
            transport: try ACMEURLSessionTransport(trustedCAFile: path.pebble.trustedCAFile),
            responder: path.responder, log: { logged.add($0) })
        manager.tunnelChanged(up: true)
        guard case .issued(let renewal) = manager.pass() else {
            return XCTFail("not issued: \(logged.all)\nPebble log:\n\(path.pebble.log)")
        }
        // What serve's public listener loads, and the watcher reloads: the name, the key, the modes.
        let identity = try TLSListener.loadServable(certificatePath: certificatePath, keyPath: keyPath,
                                                    host: path.hostname)
        let notAfter = try XCTUnwrap(TLSListener.notAfter(identity.leaf))
        XCTAssertLessThan(renewal, notAfter)
        for file in [certificatePath, keyPath] {
            let attributes = try FileManager.default.attributesOfItem(atPath: file)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, file)
        }
        // One line per milestone, and never a key, a token or a nonce.
        let lines = logged.all
        XCTAssertTrue(lines.contains { $0.hasPrefix("ordered a certificate for \(path.hostname)") }, "\(lines)")
        XCTAssertTrue(lines.contains("validated \(path.hostname)"), "\(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("issued a certificate for \(path.hostname)") }, "\(lines)")
        XCTAssertFalse(lines.joined().contains("PRIVATE KEY"))

        // The next pass finds it servable and leaves it until the renewal ARI suggested.
        guard case .serving(let next) = manager.pass() else { return XCTFail("the second pass ordered again") }
        XCTAssertLessThan(next, notAfter)
        let facts = RelayCertificateReport.facts(certificatePath: certificatePath, hostname: path.hostname,
                                                 stateDirectory: directory + "/acme", now: Date())
        XCTAssertEqual(facts.certificate, .valid(notAfter: notAfter))
        XCTAssertNotNil(facts.state?.lastIssuedAt)
        XCTAssertNotNil(facts.state?.nextRenewal)
        XCTAssertEqual(facts.state?.attempts.map(\.outcome), [.issued])

        // Days later, past the renewal: a serve restarted then orders the replacement, naming the
        // certificate it replaces (ARI's `replaces`), which Pebble checks against what it issued.
        let later = notAfter - 3_600
        let renewing = try ACMECertificateManager(
            hostname: path.hostname,
            options: .init(directoryURL: path.pebble.directoryURL.absoluteString, contact: "device@example.com",
                           caFile: path.pebble.trustedCAFile),
            certificatePath: certificatePath, keyPath: keyPath, stateDirectory: directory + "/acme",
            accountKeys: accountKeys,
            transport: try ACMEURLSessionTransport(trustedCAFile: path.pebble.trustedCAFile),
            responder: path.responder, now: { later }, log: { logged.add($0) })
        renewing.tunnelChanged(up: true)
        guard case .issued = renewing.pass() else {
            return XCTFail("not renewed: \(logged.all)\nPebble log:\n\(path.pebble.log)")
        }
        XCTAssertTrue(logged.all.contains { $0.hasPrefix("renewal due for \(path.hostname)") }, "\(logged.all)")
        let renewed = try TLSListener.loadServable(certificatePath: certificatePath, keyPath: keyPath,
                                                   host: path.hostname)
        let before = try XCTUnwrap(ACMECertificateID.parts(of: Array(SecCertificateCopyData(identity.leaf) as Data)))
        let after = try XCTUnwrap(ACMECertificateID.parts(of: Array(SecCertificateCopyData(renewed.leaf) as Data)))
        XCTAssertNotEqual(before.serial, after.serial, "the renewal installed a new certificate")
        // The first attempt is past the week the history keeps, ninety days earlier on this clock.
        let renewedState = ACMEState.load(from: directory + "/acme")
        XCTAssertEqual(renewedState?.attempts.map(\.outcome), [.issued])
        XCTAssertEqual(try XCTUnwrap(renewedState?.lastIssuedAt).timeIntervalSince(later), 0, accuracy: 0.001)
        XCTAssertEqual(path.pebble.log.components(separatedBy: "Issued certificate serial").count - 1, 2)
    }

    func testTheTunnelComesFirstThenTheCertificateThenThePublicListener() throws {
        let path = try makePath()
        defer { path.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("acme-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let manager = try ACMECertificateManager(
            hostname: path.hostname,
            options: .init(directoryURL: path.pebble.directoryURL.absoluteString, contact: nil,
                           caFile: path.pebble.trustedCAFile),
            certificatePath: directory + "/tls/fullchain.pem", keyPath: directory + "/tls/privkey.pem",
            stateDirectory: directory + "/acme", accountKeys: accountKeys,
            transport: try ACMEURLSessionTransport(trustedCAFile: path.pebble.trustedCAFile),
            responder: path.responder, log: { _ in })
        defer { manager.stop() }
        // Serve's public listener stands in as an echo listener: it binds once the certificate is there.
        let publicListener = try EchoListener()
        defer { publicListener.stop() }
        let routes = path.routes
        let port = publicListener.port
        manager.start { routes.setPublicListener(port) }
        // While the tunnel is reported down, nothing is ordered and the public listener has no route.
        usleep(500_000)
        XCTAssertNil(path.routes.publicListener)
        XCTAssertFalse(path.pebble.log.contains("order-plz"), "an order went out before the tunnel was up")
        manager.tunnelChanged(up: true)
        let deadline = Date().addingTimeInterval(60)
        while path.routes.publicListener == nil, Date() < deadline { usleep(50_000) }
        XCTAssertEqual(path.routes.publicListener, publicListener.port, "Pebble log:\n\(path.pebble.log)")
        XCTAssertNoThrow(try TLSListener.loadServable(certificatePath: directory + "/tls/fullchain.pem",
                                                      keyPath: directory + "/tls/privkey.pem", host: path.hostname))
    }
}
