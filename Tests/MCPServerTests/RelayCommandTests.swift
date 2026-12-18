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
// ABOUTME: The `relay` command and `serve --relay`: argument parsing, where the token comes from, what enrolment stores.
// ABOUTME: Enrolment runs against a scripted relay and an in-memory key; no network, and files in a temporary directory.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class RelayCommandTests: XCTestCase {

    private var directory = ""

    override func setUp() {
        directory = NSTemporaryDirectory() + "relay-command-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    // MARK: - Parsing

    func testEnrolParsesItsOptions() throws {
        let endpoint = try RelayEndpoint("https://tunnel.relay.example")
        XCTAssertEqual(try RelayCommand.parseArguments(["enroll", "--relay", "https://Tunnel.Relay.example"]),
                       .enrol(.init(endpoint: endpoint, token: .environment, caFile: nil, newKey: false)))
        XCTAssertEqual(
            try RelayCommand.parseArguments(["enroll", "--relay", "https://tunnel.relay.example", "--token", "mre1_x",
                                             "--ca-file", "/tmp/ca.pem", "--new-key"]),
            .enrol(.init(endpoint: endpoint, token: .argument("mre1_x"), caFile: "/tmp/ca.pem", newKey: true)))
        XCTAssertEqual(
            try RelayCommand.parseArguments(["enroll", "--token-stdin", "--relay", "https://tunnel.relay.example"]),
            .enrol(.init(endpoint: endpoint, token: .standardInput, caFile: nil, newKey: false)))
        XCTAssertEqual(try RelayCommand.parseArguments(["status"]), .status)
    }

    func testRefusedCommandLines() {
        let missing = CLIArgumentError.missingArgument("a command: enroll, status or trust-certificate", command: "relay")
        XCTAssertThrowsError(try RelayCommand.parseArguments([])) { XCTAssertEqual($0 as? CLIArgumentError, missing) }
        XCTAssertThrowsError(try RelayCommand.parseArguments(["--relay"])) {
            XCTAssertEqual($0 as? CLIArgumentError, missing)
        }
        XCTAssertThrowsError(try RelayCommand.parseArguments(["enroll"])) {
            XCTAssertEqual($0 as? CLIArgumentError, .missingArgument("--relay <url>", command: "relay"))
        }
        XCTAssertThrowsError(try RelayCommand.parseArguments(["enroll", "--relay"])) {
            XCTAssertEqual($0 as? CLIArgumentError, .missingValue(flag: "--relay"))
        }
        XCTAssertThrowsError(try RelayCommand.parseArguments(["enroll", "--relay", "https://r.example", "--token"])) {
            XCTAssertEqual($0 as? CLIArgumentError, .missingValue(flag: "--token"))
        }
        XCTAssertThrowsError(try RelayCommand.parseArguments(["enroll", "--relay", "https://r.example",
                                                              "--token=mre1_secret"])) {
            XCTAssertEqual($0 as? CLIArgumentError, .missingValue(flag: "--token"))
            XCTAssertFalse($0.localizedDescription.contains("mre1_secret"), "the token is not echoed")
        }
        XCTAssertThrowsError(try RelayCommand.parseArguments(["status", "now"])) {
            XCTAssertEqual($0 as? CLIArgumentError, .unexpectedArgument("now", command: "relay"))
        }
        XCTAssertThrowsError(try RelayCommand.parseArguments(["pair"])) {
            XCTAssertEqual($0 as? CLIArgumentError, .unexpectedArgument("pair", command: "relay"))
        }
        XCTAssertThrowsError(try RelayCommand.parseArguments(["enroll", "--relay", "http://tunnel.relay.example"])) {
            XCTAssertEqual($0 as? PublicURL.ParseError, .notHTTPS("http://tunnel.relay.example"))
        }
        XCTAssertThrowsError(try RelayCommand.parseArguments(["enroll", "--relay", "https://bad_name.example"])) {
            XCTAssertEqual($0 as? RelayEndpoint.ParseError, .notAHostname("bad_name.example"))
        }
    }

    func testTheEndpointDerivesTheTunnelURL() throws {
        let standard = try RelayEndpoint("https://Tunnel.Relay.Example/")
        XCTAssertEqual(standard.host, "tunnel.relay.example")
        XCTAssertEqual(standard.url, "https://tunnel.relay.example")
        XCTAssertEqual(standard.tunnelURL?.absoluteString, "wss://tunnel.relay.example:443/tunnel/v2")
        let custom = try RelayEndpoint("https://localhost:8443")
        XCTAssertEqual(custom.url, "https://localhost:8443")
        XCTAssertEqual(custom.tunnelURL?.absoluteString, "wss://localhost:8443/tunnel/v2")
        XCTAssertLessThanOrEqual(RelayEndpoint.agent.utf8.count, RelayTunnelLimits.maxAgent)
        XCTAssertTrue(RelayEndpoint.agent.hasPrefix("mirroir-mcp/"))
    }

    // MARK: - Token

    func testTheTokenComesFromTheOptionStandardInputOrTheEnvironment() throws {
        var environment = RelayCommand.Environment()
        environment.variables = [RelayCommand.tokenVariable: " from-env\n"]
        environment.readLine = { "from-stdin  " }
        XCTAssertEqual(try RelayCommand.token(from: .argument("from-arg"), environment: environment),
                       Array("from-arg".utf8))
        XCTAssertEqual(try RelayCommand.token(from: .standardInput, environment: environment),
                       Array("from-stdin".utf8))
        XCTAssertEqual(try RelayCommand.token(from: .environment, environment: environment), Array("from-env".utf8))

        environment.variables = [:]
        environment.readLine = { nil }
        for source in [RelayCommand.TokenSource.environment, .standardInput, .argument("  ")] {
            XCTAssertThrowsError(try RelayCommand.token(from: source, environment: environment)) {
                XCTAssertEqual($0 as? RelayCommand.Failure, .noToken)
            }
        }
        XCTAssertThrowsError(try RelayCommand.token(from: .argument(String(repeating: "t", count: 256)),
                                                    environment: environment)) {
            XCTAssertEqual($0 as? RelayCommand.Failure, .tokenTooLong(256))
        }
    }

    // MARK: - Enrolment

    private func environment(relay: EnrolmentRelay, keyStore: InMemoryKeyStore, dialer: FakeRelayDialer,
                             caFiles: Collected<String?> = Collected()) -> RelayCommand.Environment {
        dialer.onDial = { transport, _ in
            transport.onFrame = { frame, transport in relay.handle(frame, transport) }
            DispatchQueue.global().async { transport.deliver(.opened) }
        }
        var environment = RelayCommand.Environment()
        environment.directory = directory
        environment.keyStore = keyStore
        environment.variables = [:]
        environment.readLine = { nil }
        environment.dialer = { caFile in
            caFiles.add(caFile)
            return dialer
        }
        environment.scheduler = ManualScheduler(immediate: true)
        environment.now = { Date(timeIntervalSince1970: 1_800_000_000) }
        return environment
    }

    private func enrolAction(token: String = String(decoding: TestRelay.token, as: UTF8.self), caFile: String? = nil,
                             newKey: Bool = false) throws -> RelayCommand.Action {
        .enrol(.init(endpoint: try RelayEndpoint("https://\(TestRelay.hostname)"), token: .argument(token),
                     caFile: caFile, newKey: newKey))
    }

    func testEnrolmentStoresTheHostnameInAPrivateFileAndNeverTheToken() throws {
        let relay = EnrolmentRelay()
        let keyStore = InMemoryKeyStore()
        let caFiles = Collected<String?>()
        let environment = environment(relay: relay, keyStore: keyStore, dialer: FakeRelayDialer(), caFiles: caFiles)

        let output = try RelayCommand.perform(try enrolAction(caFile: "/tmp/ca.pem"), environment: environment)
        XCTAssertTrue(output.contains("https://\(TestRelay.deviceHostname)"), output)
        XCTAssertTrue(output.contains("serve --relay --public-url https://\(TestRelay.deviceHostname)"), output)
        XCTAssertEqual(relay.presentedTokens, [TestRelay.token])
        XCTAssertEqual(keyStore.events, ["create active"], "the key is stored before the first ENROL")
        XCTAssertEqual(caFiles.values, ["/tmp/ca.pem"])

        let key = try XCTUnwrap(keyStore.current)
        let thumbprint = try XCTUnwrap(RelayTunnelSignature.thumbprint(publicKey: key.publicKey))
        XCTAssertEqual(try RelayEnrolmentStore.load(from: directory), RelayEnrolment(
            relayURL: "https://\(TestRelay.hostname)", deviceHostname: TestRelay.deviceHostname,
            trustedCAFile: "/tmp/ca.pem", keyThumbprint: OAuthSecret.base64URL(thumbprint),
            enrolledAt: Date(timeIntervalSince1970: 1_800_000_000)))

        let path = RelayEnrolmentStore.path(in: directory)
        let fileMode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(fileMode.uint16Value, 0o600)
        let directoryMode = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: directory)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(directoryMode.uint16Value, 0o700)
        let token = String(decoding: TestRelay.token, as: UTF8.self)
        for file in try FileManager.default.contentsOfDirectory(atPath: directory) {
            let text = try String(contentsOfFile: directory + "/" + file, encoding: .utf8)
            XCTAssertFalse(text.contains(token), "\(file) holds the token")
        }
        XCTAssertFalse(output.contains(token))
    }

    func testEnrollingAgainWithASpentTokenFindsTheExistingEnrolment() throws {
        let relay = EnrolmentRelay()
        let keyStore = InMemoryKeyStore()
        let environment = environment(relay: relay, keyStore: keyStore, dialer: FakeRelayDialer())
        _ = try RelayCommand.perform(try enrolAction(), environment: environment)
        try FileManager.default.removeItem(atPath: RelayEnrolmentStore.path(in: directory))

        // The record was lost but the key was not: the relay refuses the ENROL and the ATTACH that follows succeeds.
        let output = try RelayCommand.perform(try enrolAction(), environment: environment)
        XCTAssertTrue(output.contains(TestRelay.deviceHostname))
        XCTAssertEqual(keyStore.events, ["create active"], "the same key is used")
        XCTAssertEqual(try RelayEnrolmentStore.load(from: directory)?.deviceHostname, TestRelay.deviceHostname)
    }

    func testAMacWithoutASecureEnclaveIsRefusedBeforeAnythingElse() throws {
        let keyStore = InMemoryKeyStore(canCreateKeys: false)
        let caFiles = Collected<String?>()
        let environment = environment(relay: EnrolmentRelay(), keyStore: keyStore, dialer: FakeRelayDialer(),
                                      caFiles: caFiles)
        let pairing = RelayCommand.Action.enrol(.init(endpoint: try RelayEndpoint("https://\(TestRelay.hostname)"),
                                                      token: .pairing, caFile: nil, newKey: false))
        for action in [try enrolAction(), pairing] {
            XCTAssertThrowsError(try RelayCommand.perform(action, environment: environment)) {
                XCTAssertEqual($0.localizedDescription, "Relay pairing needs a Mac with Apple silicon or a T2 chip, "
                               + "the same Macs iPhone Mirroring needs.")
            }
        }
        XCTAssertTrue(caFiles.values.isEmpty, "nothing was dialled")
        XCTAssertTrue(keyStore.events.isEmpty, "no key was made")
        XCTAssertNil(try RelayEnrolmentStore.load(from: directory))
    }

    func testARefusedTokenStoresNothing() throws {
        let environment = environment(relay: EnrolmentRelay(), keyStore: InMemoryKeyStore(), dialer: FakeRelayDialer())
        XCTAssertThrowsError(try RelayCommand.perform(try enrolAction(token: "mre1_wrong"), environment: environment)) {
            XCTAssertEqual($0 as? RelayEnroller.Failure, .tokenRefused)
            XCTAssertFalse($0.localizedDescription.contains("mre1_wrong"))
        }
        XCTAssertNil(try RelayEnrolmentStore.load(from: directory))
    }

    func testNewKeyKeepsTheOldKeyUntilTheRelayAcceptsTheNewOne() throws {
        let keyStore = InMemoryKeyStore()
        let relay = EnrolmentRelay()
        let environment = environment(relay: relay, keyStore: keyStore, dialer: FakeRelayDialer())
        _ = try RelayCommand.perform(try enrolAction(), environment: environment)
        let first = try XCTUnwrap(keyStore.current?.publicKey)

        // The token is spent, so the relay refuses the new key: the old key and its record stay.
        XCTAssertThrowsError(try RelayCommand.perform(try enrolAction(newKey: true), environment: environment)) {
            XCTAssertEqual($0 as? RelayEnroller.Failure, .tokenRefused)
        }
        XCTAssertEqual(keyStore.current?.publicKey, first, "a refused enrolment retires nothing")
        XCTAssertEqual(try RelayEnrolmentStore.load(from: directory)?.keyThumbprint,
                       RelayTunnelSignature.thumbprintText(of: try XCTUnwrap(keyStore.current)))
        let candidate = try XCTUnwrap(keyStore.key(.candidate)?.publicKey)
        XCTAssertNotEqual(candidate, first)
        XCTAssertNoThrow(try RelayServe.prepare(.init(caFile: nil), publicHost: TestRelay.deviceHostname,
                                                directory: directory, keyStore: keyStore),
                         "serve still finds the key that is enrolled")

        // With a token the relay takes, the same candidate enrols and only then replaces the old key.
        relay.allow(token: Array("mre1_second".utf8))
        _ = try RelayCommand.perform(try enrolAction(token: "mre1_second", newKey: true), environment: environment)
        XCTAssertEqual(keyStore.events, ["create active", "create candidate", "promote"])
        XCTAssertEqual(keyStore.current?.publicKey, candidate)
        XCTAssertNil(keyStore.key(.candidate))
        XCTAssertEqual(try RelayEnrolmentStore.load(from: directory)?.keyThumbprint,
                       RelayTunnelSignature.thumbprintText(of: try XCTUnwrap(keyStore.current)))
    }

    func testAPromotionCutShortIsFinishedByTheNextCommand() throws {
        let keyStore = InMemoryKeyStore()
        let environment = environment(relay: EnrolmentRelay(), keyStore: keyStore, dialer: FakeRelayDialer())
        _ = try keyStore.createKey(.active)
        let candidate = try keyStore.createKey(.candidate)
        // The record names the candidate: the relay accepted it and the process died before the promotion.
        try RelayEnrolmentStore.save(
            RelayEnrolment(relayURL: "https://\(TestRelay.hostname)", deviceHostname: TestRelay.deviceHostname,
                           trustedCAFile: nil, keyThumbprint: RelayTunnelSignature.thumbprintText(of: candidate),
                           enrolledAt: Date(timeIntervalSince1970: 1_800_000_000)),
            to: directory)
        let prepared = try RelayServe.prepare(.init(caFile: nil), publicHost: TestRelay.deviceHostname,
                                              directory: directory, keyStore: keyStore)
        XCTAssertEqual(prepared.key.publicKey, candidate.publicKey)
        XCTAssertEqual(keyStore.current?.publicKey, candidate.publicKey)
        XCTAssertNil(keyStore.key(.candidate))
        XCTAssertFalse(try RelayCommand.perform(.status, environment: environment).contains("not the one that enrolled"))
    }

    // MARK: - Status

    func testStatusBeforeAndAfterEnrolment() throws {
        let keyStore = InMemoryKeyStore()
        let environment = environment(relay: EnrolmentRelay(), keyStore: keyStore, dialer: FakeRelayDialer())
        let before = try RelayCommand.perform(.status, environment: environment)
        XCTAssertTrue(before.contains("Not enrolled"), before)
        XCTAssertTrue(before.contains("Device key: none"), before)

        _ = try RelayCommand.perform(try enrolAction(), environment: environment)
        let after = try RelayCommand.perform(.status, environment: environment)
        XCTAssertTrue(after.contains("Relay: https://\(TestRelay.hostname)"), after)
        XCTAssertTrue(after.contains("This Mac's address: https://\(TestRelay.deviceHostname)"), after)
        XCTAssertTrue(after.contains("thumbprint "), after)
        XCTAssertFalse(after.contains("not the one that enrolled"), after)

        XCTAssertTrue(after.contains("Tunnel: no report yet"), after)

        try RelayTunnelState(phase: .stopped, detail: "tunnel stopped and will not reconnect: revoked",
                             at: Date(timeIntervalSince1970: 1_799_999_990), pid: getpid()).save(to: directory)
        XCTAssertTrue(try RelayCommand.perform(.status, environment: environment)
            .contains("Tunnel: tunnel stopped and will not reconnect: revoked (10 s ago)"))

        try keyStore.deleteKey(.active)
        _ = try keyStore.createKey(.active)
        _ = try keyStore.createKey(.candidate)
        let replaced = try RelayCommand.perform(.status, environment: environment)
        XCTAssertTrue(replaced.contains("The device key is not the one that enrolled"), replaced)
        XCTAssertTrue(replaced.contains("A new device key waits for its enrolment"), replaced)
    }

    func testAMalformedOrExposedRecordIsRefused() throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: NSNumber(value: 0o700)])
        let path = RelayEnrolmentStore.path(in: directory)
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data("{}".utf8),
                                                     attributes: [.posixPermissions: NSNumber(value: 0o600)]))
        XCTAssertThrowsError(try RelayEnrolmentStore.load(from: directory)) {
            XCTAssertEqual($0 as? RelayEnrolmentStore.StoreError, .malformed(path))
        }
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: path)
        XCTAssertThrowsError(try RelayEnrolmentStore.load(from: directory)) {
            XCTAssertEqual($0 as? PrivateFile.LoadError, .permissionsTooOpen(path, mode: 0o644))
        }
    }

    // MARK: - serve --relay

    func testServeRelayNeedsPublicMode() throws {
        XCTAssertThrowsError(try ServeCommand.parseArguments(["--relay"])) {
            XCTAssertEqual($0 as? ServeArgumentError, .relayWithoutPublicURL)
        }
        XCTAssertThrowsError(try ServeCommand.parseArguments(
            ["--public-url", "https://phone.example.com", "--relay-ca-file", "/tmp/ca.pem"])) {
            XCTAssertEqual($0 as? ServeArgumentError, .relayOptionWithoutRelay("--relay-ca-file"))
        }
        XCTAssertNil(try ServeCommand.parseArguments(["--public-url", "https://phone.example.com"]).relay)
        XCTAssertEqual(try ServeCommand.parseArguments(["--public-url", "https://phone.example.com", "--relay"]).relay,
                       RelayServe.Options(caFile: nil))
        XCTAssertEqual(
            try ServeCommand.parseArguments(["--relay", "--relay-ca-file", "/tmp/ca.pem", "--public-url",
                                             "https://phone.example.com"]).relay,
            RelayServe.Options(caFile: "/tmp/ca.pem"))
        XCTAssertFalse(EnvConfig.serveRelay)
        XCTAssertEqual(EnvConfig.relayCAFile, "")
    }

    func testServeRelayRefusesToStartWithoutAMatchingEnrolment() throws {
        let keyStore = InMemoryKeyStore()
        let options = RelayServe.Options(caFile: nil)
        XCTAssertThrowsError(try RelayServe.prepare(options, publicHost: TestRelay.deviceHostname,
                                                    directory: directory, keyStore: keyStore)) {
            XCTAssertEqual($0 as? RelayServe.SetupError, .notEnrolled)
        }
        let environment = environment(relay: EnrolmentRelay(), keyStore: keyStore, dialer: FakeRelayDialer())
        _ = try RelayCommand.perform(try enrolAction(), environment: environment)

        XCTAssertThrowsError(try RelayServe.prepare(options, publicHost: "phone.example.com",
                                                    directory: directory, keyStore: keyStore)) {
            XCTAssertEqual($0 as? RelayServe.SetupError,
                           .hostMismatch(publicHost: "phone.example.com", deviceHostname: TestRelay.deviceHostname))
        }
        let prepared = try RelayServe.prepare(options, publicHost: TestRelay.deviceHostname,
                                              directory: directory, keyStore: keyStore)
        XCTAssertEqual(prepared.endpoint.host, TestRelay.hostname)
        XCTAssertEqual(prepared.key.publicKey, keyStore.current?.publicKey)

        try keyStore.deleteKey(.active)
        XCTAssertThrowsError(try RelayServe.prepare(options, publicHost: TestRelay.deviceHostname,
                                                    directory: directory, keyStore: keyStore)) {
            XCTAssertEqual($0 as? RelayServe.SetupError, .noDeviceKey)
        }
    }

    func testServeClosesItsTunnelWithAGoawayWhenAskedToStop() throws {
        let keyStore = InMemoryKeyStore()
        let relay = EnrolmentRelay()
        let dialer = FakeRelayDialer()
        let environment = environment(relay: relay, keyStore: keyStore, dialer: dialer)
        _ = try RelayCommand.perform(try enrolAction(), environment: environment)
        let enrolment = try XCTUnwrap(try RelayEnrolmentStore.load(from: directory))
        let prepared = RelayServe.Prepared(endpoint: try RelayEndpoint(enrolment.relayURL), enrolment: enrolment,
                                           key: try XCTUnwrap(keyStore.current), dialer: dialer)
        let dialled = dialer.transports.count
        let answered = relay.answered

        // No stream is opened, so the local port is never dialled.
        let serve = RelayServe.start(prepared, routes: RelayStreamRoutes(publicListener: 9), directory: directory)
        let deadline = Date().addingTimeInterval(10)
        while relay.answered == answered, Date() < deadline { usleep(1_000) }
        // The relay has answered; the client reports the tunnel once it has read that answer.
        while RelayTunnelState.load(from: directory)?.phase != .up, Date() < deadline { usleep(1_000) }
        XCTAssertEqual(RelayTunnelState.load(from: directory)?.phase, .up)
        XCTAssertTrue(serve.stop(waitingUpTo: 10), "the tunnel did not stop")
        let state = try XCTUnwrap(RelayTunnelState.load(from: directory))
        XCTAssertEqual(state.phase, .stopped)
        XCTAssertEqual(state.pid, getpid())
        XCTAssertTrue(state.writerIsAlive)
        let transport = try XCTUnwrap(dialer.transports.dropFirst(dialled).first)
        XCTAssertEqual(transport.sent.last, goaway(.noError))
        XCTAssertTrue(transport.isClosed)
    }

    func testATunnelAnotherMachineTakesTellsThePersonAtTheMacOnce() throws {
        let keyStore = InMemoryKeyStore()
        let relay = EnrolmentRelay()
        let dialer = FakeRelayDialer()
        _ = try RelayCommand.perform(try enrolAction(),
                                     environment: environment(relay: relay, keyStore: keyStore, dialer: dialer))
        let enrolment = try XCTUnwrap(try RelayEnrolmentStore.load(from: directory))
        let prepared = RelayServe.Prepared(endpoint: try RelayEndpoint(enrolment.relayURL), enrolment: enrolment,
                                           key: try XCTUnwrap(keyStore.current), dialer: dialer)
        let dialled = dialer.transports.count
        let notifier = RecordingNotifier()
        let serve = RelayServe.start(prepared, routes: RelayStreamRoutes(publicListener: 9), directory: directory,
                                     notifier: notifier)
        let deadline = Date().addingTimeInterval(10)
        while RelayTunnelState.load(from: directory)?.phase != .up, Date() < deadline { usleep(1_000) }
        XCTAssertTrue(notifier.shown.isEmpty, "a tunnel that comes up tells nobody")
        let transport = try XCTUnwrap(dialer.transports.dropFirst(dialled).first)
        transport.deliver(goaway(.replaced))
        XCTAssertTrue(serve.stop(waitingUpTo: 10), "the tunnel did not stop")
        XCTAssertEqual(RelayTunnelState.load(from: directory)?.phase, .stopped)
        XCTAssertEqual(notifier.shown.map(\.title), ["Another machine took this Mac's relay tunnel"])
        XCTAssertTrue(notifier.shown.first?.message.contains(enrolment.relayURL) == true)
        XCTAssertTrue(notifier.shown.first?.message.contains("--new-key") == true)
    }

    func testOnlyATakenTunnelCallsForANotification() {
        let ready = TestRelay().limits
        let quiet: [RelayTunnelClient.Status] = [
            .connecting, .ready(ready), .waiting(delay: 1, after: .transport(.lost)),
            .stopped(.deviceRevoked), .stopped(.shutdown), .stopped(.authFailed),
        ]
        for status in quiet {
            XCTAssertNil(RelayServe.alarm(for: status, relay: "https://relay.example"), "\(status)")
        }
        XCTAssertNotNil(RelayServe.alarm(for: .stopped(.replaced), relay: "https://relay.example"))
    }

    func testTheNotificationTextIsAnArgumentOfTheScriptAndNeverItsText() {
        let hostile = "\" & do shell script \"touch /tmp/owned\" & \""
        let arguments = OsascriptNotifier.arguments(title: hostile, message: hostile)
        let script = arguments.enumerated().filter { $0.offset.isMultiple(of: 2) == false && $0.offset < 6 }
        XCTAssertEqual(arguments.count, 8)
        XCTAssertTrue(script.allSatisfy { !$0.element.contains("shell") }, "\(arguments)")
        XCTAssertEqual(Array(arguments.suffix(2)), [hostile, hostile])
    }

    func testTheTunnelLogNamesHostsAndCodesOnly() {
        let ready = TestRelay().limits
        func line(_ status: RelayTunnelClient.Status) -> String {
            RelayServe.describe(status, relay: "https://tunnel.relay.example", expectedHostname: ready.deviceHostname)
        }
        XCTAssertEqual(line(.connecting), "connecting to https://tunnel.relay.example")
        XCTAssertTrue(line(.ready(ready)).hasPrefix("tunnel up: https://\(ready.deviceHostname) reaches this Mac"))
        let renamed = RelayTunnelFrame.Ready(deviceHostname: "other.relay.example", maxStreams: 1,
                                             initialWindow: 16_384, pingIntervalSecs: 5, idleTimeoutSecs: 6)
        XCTAssertTrue(line(.ready(renamed)).contains("names this Mac other.relay.example"))
        XCTAssertEqual(line(.waiting(delay: 2, after: .relayGoaway(code: 0x0006))),
                       "tunnel down (the relay closed it: IDLE_TIMEOUT); next attempt in 2.0 s")
        XCTAssertEqual(line(.waiting(delay: 60, after: .transport(.httpStatus(429)))),
                       "tunnel down (the relay answered HTTP 429); next attempt in 60.0 s")
        XCTAssertTrue(line(.stopped(.replaced)).hasPrefix("tunnel stopped and will not reconnect: another machine attached"))
    }
}

/// Keeps the notifications serve would show, instead of showing them.
private final class RecordingNotifier: UserNotifying, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [(title: String, message: String)] = []

    var shown: [(title: String, message: String)] {
        lock.withLock { kept }
    }

    func notify(title: String, message: String) -> Bool {
        lock.withLock { kept.append((title: title, message: message)) }
        return true
    }
}
