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
// ABOUTME: The whole setup of `mirroir-mcp relay` in one run: pair, enrol, agree, install, tunnel, certificate, approval.
// ABOUTME: The steps are the production ones, against an in-test relay and a real Pebble; launchctl runs the agent here.

import XCTest
@testable import mirroir_mcp

/// Dials the in-test relay's port in place of 443, which a pairing requires and a test cannot
/// bind. The TLS, the WebSocket and the host name are the production dialer's.
private struct PortMappingDialer: RelayTransportDialing {
    let real: any RelayTransportDialing
    let loopback: RelayEndpoint

    func dial(_ endpoint: RelayEndpoint,
              onEvent: @escaping @Sendable (RelayTransportEvent) -> Void) -> any RelayTransport {
        real.dial(loopback, onEvent: onEvent)
    }
}

/// The agent launchd would start from the plist: serve's tunnel and certificate manager, built
/// from the plist's own arguments. A double of the process only: launchctl changes the login
/// session of whoever runs the tests.
private final class InProcessAgent: @unchecked Sendable {
    // @unchecked Sendable: every `var` is guarded by `lock`.
    private let directory: String
    private let keyStore: InMemoryKeyStore
    private let loopback: RelayEndpoint
    private let routes = RelayStreamRoutes()
    private let lock = NSLock()
    private var tunnel: RelayServe?
    private var manager: ACMECertificateManager?
    private var serveConfig: ServeConfig?

    init(directory: String, keyStore: InMemoryKeyStore, loopback: RelayEndpoint) {
        self.directory = directory
        self.loopback = loopback
        self.keyStore = keyStore
    }

    /// What serve's parser read in the plist.
    var config: ServeConfig? { lock.withLock { serveConfig } }

    /// Answer launchctl: `print` finds no agent, `bootstrap` starts this one from the plist it names.
    func launchctl(_ arguments: [String]) -> LaunchctlResult {
        guard arguments.first == "bootstrap", let plist = arguments.last else {
            return LaunchctlResult(status: 113, output: "Could not find service")
        }
        do {
            try start(plist: plist)
            return LaunchctlResult(status: 0, output: "")
        } catch {
            return LaunchctlResult(status: 1, output: error.localizedDescription)
        }
    }

    private func start(plist: String) throws {
        let arguments = try XCTUnwrap(DoctorViewerCheck.agentArguments(plistPath: plist))
        let verb = try XCTUnwrap(arguments.firstIndex(of: ServeCommand.commandName))
        let config = try ServeCommand.parseArguments(Array(arguments[(verb + 1)...]))
        let publicMode = try XCTUnwrap(config.publicMode)
        let relay = try XCTUnwrap(config.relay)
        let acme = try XCTUnwrap(relay.certificate)
        let checked = try RelayServe.prepare(relay, publicHost: publicMode.publicURL.host, directory: directory,
                                             keyStore: keyStore)
        let prepared = RelayServe.Prepared(endpoint: checked.endpoint, enrolment: checked.enrolment, key: checked.key,
                                           dialer: PortMappingDialer(real: checked.dialer, loopback: loopback))
        let routes = routes
        let manager = try ACMECertificateManager(
            hostname: publicMode.publicURL.host, options: acme, certificatePath: publicMode.certificatePath,
            keyPath: publicMode.keyPath, stateDirectory: directory + "/acme", accountKeys: SoftwareAccountKeys(),
            transport: try ACMEURLSessionTransport(trustedCAFile: acme.caFile),
            responder: ACMEChallengeResponder(onPort: { routes.setChallenge($0) }), log: { _ in })
        manager.start {}
        let tunnel = RelayServe.start(prepared, routes: routes, relayed: RelayedPeers(), directory: directory,
                                      notifier: KeptNotifications(), onTunnel: { manager.tunnelChanged(up: $0) })
        lock.withLock {
            serveConfig = config
            self.manager = manager
            self.tunnel = tunnel
        }
    }

    func stop() {
        let (tunnel, manager) = lock.withLock { (self.tunnel, self.manager) }
        manager?.stop()
        tunnel?.stop(waitingUpTo: RelayServe.exitTimeout)
    }
}

/// Not named "...IntegrationTests", for the reason `RelayConsoleRealServerTests` gives.
final class RelaySetupFlowTests: XCTestCase {

    /// Long enough for the pairing's first poll (5 s) and an issuance on a busy CI Mac.
    private static let deadline: TimeInterval = 60
    private static let relayHost = "localhost"

    private var directory = ""
    private var cleanUp: [() -> Void] = []

    override func setUpWithError() throws {
        directory = try ApprovalSocketDirectory.make()
    }

    override func tearDown() {
        cleanUp.reversed().forEach { $0() }
        cleanUp = []
        try? FileManager.default.removeItem(atPath: directory)
    }

    /// The relay: it enrols the Mac that presents the pairing's token, then carries its streams.
    private func startRelay(hostname: String) throws -> (server: RelayLoopbackServer, clients: InTestRelayClientSide) {
        let control = InTestRelayControlSide(deviceHostname: hostname,
                                             token: try RelayPairingFixtures.pairing(.enrolmentToken))
        // The device name resolves to ::1 (see scripts/ci/install-pebble.sh), so the relay listens there.
        let clients = try InTestRelayClientSide(deviceHostname: hostname, host: "::1")
        let server = try RelayLoopbackServer { connection in
            clients.attach(connection)
            connection.onFrame = { frame, connection in
                if !control.handle(frame, connection) { clients.handle(frame) }
            }
        }
        cleanUp.append {
            server.stop()
            clients.stop()
        }
        return (server, clients)
    }

    /// What the relay's site answers: a code to show, then the approval of the person's account.
    private func pairingAnswers() throws -> ScriptedPairingExchange {
        let grant = PairingAnswers.grantBody(deviceCode: try RelayPairingFixtures.pairing(.deviceCode),
                                             userCode: try RelayPairingFixtures.pairing(.userCode),
                                             uri: "https://\(Self.relayHost)/pair")
        return ScriptedPairingExchange(SteppingScheduler(), [
            PairingAnswers.reply(200, body: grant), try PairingAnswers.fixtureApproval(host: Self.relayHost),
        ])
    }

    private func installPaths() throws -> InstallAgentPaths {
        let binary = directory + "/mirroir-mcp"
        try Data("binary".utf8).write(to: URL(fileURLWithPath: binary))
        return InstallAgentPaths(
            executable: binary, bundle: directory + "/config/mirroir serve.app",
            plist: directory + "/LaunchAgents/agent.plist", tokenFile: directory + "/config/serve-token",
            viewerPasswordFile: directory + "/config/viewer-password", log: directory + "/config/serve.log")
    }

    func testAMacGoesFromNothingToAnApprovedClient() throws {
        let hostname = try PebbleHarness.deviceHostname()
        let relay = try startRelay(hostname: hostname)
        let pebble = try PebbleHarness(tlsPort: relay.clients.port)
        cleanUp.append {
            pebble.stop()
            pebble.certificates.remove()
        }
        let desk = ApprovalDeskHarness()
        let approvals = ApprovalSocketServer(path: ApprovalSocket.path(in: directory), owner: desk.desk.owner)
        try approvals.start()
        cleanUp.append { approvals.stop() }
        let keyStore = InMemoryKeyStore()
        let loopback = try RelayEndpoint(relay.server.url)
        let agent = InProcessAgent(directory: directory, keyStore: keyStore, loopback: loopback)
        cleanUp.append { agent.stop() }
        let launchctl = ScriptedLaunchctl { arguments, _ in agent.launchctl(arguments) }

        let directory = directory
        let paths = try installPaths()
        let certificatePath = directory + "/tls/fullchain.pem"
        let exchange = try pairingAnswers()
        let acme = ACMECertificateManager.Options(directoryURL: pebble.directoryURL.absoluteString, contact: nil,
                                                  caFile: pebble.trustedCAFile)
        let authority = pebble.directoryURL
        let relayURL = "https://\(Self.relayHost)", relayCA = relay.server.rootFile

        let harness = ConsoleHarness(approvals: ApprovalSocketClient(path: ApprovalSocket.path(in: directory)))
        var dependencies = harness.dependencies()
        dependencies.now = { Date() }
        dependencies.enrolment = { try? RelayEnrolmentStore.load(from: directory) }
        dependencies.agentInstalled = { FileManager.default.fileExists(atPath: paths.plist) }
        dependencies.pair = { newKey, progress, confirm in
            var environment = RelayCommand.Environment()
            environment.directory = directory
            environment.keyStore = keyStore
            environment.variables = [:]
            environment.pairingExchange = { _, _ in exchange }
            environment.dialer = { PortMappingDialer(real: try RelayWebSocketDialer(trustedCAFile: $0), loopback: loopback) }
            environment.isTerminal = { true }
            environment.progress = progress
            environment.confirm = confirm
            environment.log = { _, _ in }
            environment.computerName = { "studio" }
            _ = try RelayCommand.perform(
                .enrol(.init(endpoint: try RelayEndpoint(relayURL), token: .pairing, caFile: relayCA, newKey: newKey)),
                environment: environment)
        }
        dependencies.fetchTerms = {
            try ACMETerms.fetch(directoryURL: authority,
                                transport: try ACMEURLSessionTransport(trustedCAFile: acme.caFile))
        }
        dependencies.installAgent = { hostname in
            do {
                var config = try InstallAgentCommand.relayConfig(hostname: hostname, caFile: relayCA, acme: acme)
                let publicMode = try XCTUnwrap(config.publicMode)
                config.publicMode = PublicServe.Options(publicURL: publicMode.publicURL, port: publicMode.port,
                                                        certificatePath: certificatePath,
                                                        keyPath: directory + "/tls/privkey.pem")
                return InstallAgentCommand.installAndStart(config: config, paths: paths, sign: { _ in nil },
                                                           publicSetting: nil, relaySetting: false,
                                                           launchctl: launchctl)
            } catch {
                return InstallAgentOutcome(exitCode: 1, standardError: error.localizedDescription)
            }
        }
        dependencies.tunnel = {
            let state = RelayTunnelState.load(from: directory)
            return (state, state?.writerIsAlive ?? false)
        }
        dependencies.certificate = { hostname in
            RelayCertificateReport.facts(certificatePath: certificatePath, hostname: hostname,
                                         stateDirectory: directory + "/acme", now: Date())
        }

        // The client asks once the address is on screen, and its page takes the code the panel shows.
        var handle: String?
        var submitted: ApprovalDesk.Submitted?
        let display = ScriptedConsoleDisplay([
            .when({ $0.screen == .pair && $0.pair != nil }, .copy(.code)),
            .on(.confirm, .confirmYes),
            .when({ $0.screen == .terms && $0.terms != nil }, .acceptTerms),
            .when({
                guard $0.screen == .connect else { return false }
                handle = try? desk.open()
                return true
            }, .copy(.mcpURL)),
            .when({
                guard $0.screen == .panel, let request = $0.pending.first, let handle else { return false }
                submitted = desk.desk.browser.submit(handle: handle, browser: ApprovalDeskHarness.browser,
                                                     typed: request.code)
                return true
            }, .none),
            .when({ $0.screen == .panel && $0.pending.isEmpty }, .quit),
        ], seconds: Self.deadline)

        XCTAssertEqual(RelayConsole(dependencies: dependencies).run(on: display), 0)
        XCTAssertFalse(display.timedOut, "stopped at \(display.drawnJSON.last ?? "nothing drawn")\nPebble:\n\(pebble.log)")
        let order: [RelayConsoleSnapshot.Screen] = display.screens.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        XCTAssertEqual(order, [.checks, .pair, .confirm, .terms, .start, .connect, .panel])
        // After the yes, the Pair screen is drawn while this Mac enrols: it no longer asks for the code.
        let confirmed = try XCTUnwrap(display.drawn.lastIndex { $0.screen == .confirm })
        for enrolling in display.drawn[confirmed...].compactMap(\.pair) {
            XCTAssertEqual(enrolling.approvedBy, "octocat")
        }

        // The pairing enrolled this Mac's key under the name the relay assigned.
        let enrolment = try XCTUnwrap(RelayEnrolmentStore.load(from: directory))
        XCTAssertEqual(enrolment.deviceHostname, hostname)
        XCTAssertEqual(display.drawn.first { $0.confirm != nil }?.confirm?.account, "octocat")

        // launchd was given the plist just written, and serve's parser read the relay and the terms in it.
        XCTAssertEqual(launchctl.calls.map(\.first), ["print", "bootstrap"])
        XCTAssertEqual(launchctl.calls.last?.last, paths.plist)
        XCTAssertEqual(agent.config?.publicMode?.publicURL.host, hostname)
        XCTAssertEqual(agent.config?.relay?.certificate, acme)

        // Start waited for the tunnel and for the certificate Pebble issued through it.
        let start = try XCTUnwrap(display.drawn.last { $0.screen == .start }?.start)
        XCTAssertEqual([start.agent.status, start.tunnel.status, start.certificate.status], [.ok, .ok, .ok])
        XCTAssertTrue(pebble.log.contains("Issued certificate serial"), pebble.log)
        XCTAssertNoThrow(try TLSListener.loadServable(certificatePath: certificatePath,
                                                      keyPath: directory + "/tls/privkey.pem", host: hostname))

        // The address to add is this Mac's, and the code on the panel is the one the page took.
        let mcpURL = "https://\(hostname)/mcp"
        XCTAssertEqual(harness.read(\.copied), [try RelayPairingFixtures.pairing(.userCode), mcpURL])
        XCTAssertEqual(submitted, .answered)
        guard case .approved = desk.desk.browser.outcome(handle: try XCTUnwrap(handle)) else {
            return XCTFail("the page was not told its request is approved")
        }

        // Neither secret of the pairing was ever drawn.
        for member in [RelayPairingFixtures.Member.enrolmentToken, .deviceCode] {
            let secret = try RelayPairingFixtures.pairing(member)
            XCTAssertFalse(display.drawnJSON.contains { $0.contains(secret) }, member.rawValue)
        }
    }
}
