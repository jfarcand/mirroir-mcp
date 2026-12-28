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
// ABOUTME: Tests for `mirroir-mcp install-agent`: the LaunchAgent it writes, and what it refuses or leaves untouched.
// ABOUTME: Runs against a temporary directory; nothing is written under the real home and launchctl is never called.

import XCTest
@testable import mirroir_mcp

final class InstallAgentCommandTests: XCTestCase {

    private var directory = ""
    /// A real executable to copy: an install copies the binary into the bundle.
    private var binary = ""

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "install-agent-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory + "/bin", withIntermediateDirectories: true)
        binary = directory + "/bin/mirroir-mcp"
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: binary)
    }

    /// Signing is stubbed except where a test checks the real signature.
    private let signed: (String) -> String? = { _ in nil }

    private func install(port: UInt16 = 8765, printOnly: Bool = false, viewer: Bool = false,
                         paths: InstallAgentPaths? = nil,
                         replacingAdHoc: Bool = false) -> InstallAgentOutcome {
        InstallAgentCommand.install(config: InstallAgentConfig(port: port, printOnly: printOnly, viewer: viewer),
                                    paths: paths ?? self.paths(), sign: signed,
                                    isAdHocSigned: { _ in replacingAdHoc }, viewerSetting: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(atPath: directory)
    }

    private func paths(executable: String? = nil) -> InstallAgentPaths {
        InstallAgentPaths(
            executable: executable ?? binary, bundle: directory + "/config/mirroir serve.app",
            plist: directory + "/LaunchAgents/agent.plist",
            tokenFile: directory + "/config/serve-token", viewerPasswordFile: directory + "/config/viewer-password",
            log: directory + "/config/serve.log")
    }

    private func decode(_ data: Data) throws -> [String: Any] {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try XCTUnwrap(plist as? [String: Any])
    }

    func testThePlistRunsServeInTheGUISession() throws {
        let outcome = install(port: 9100)
        XCTAssertEqual(outcome.exitCode, 0, outcome.standardError)

        let plist = try decode(try Data(contentsOf: URL(fileURLWithPath: paths().plist)))
        XCTAssertEqual(plist["Label"] as? String, "dev.mirroir.serve")
        XCTAssertEqual(plist["ProgramArguments"] as? [String],
                       [paths().bundle + "/Contents/MacOS/mirroir serve", "serve", "--port", "9100"])
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual((plist["KeepAlive"] as? [String: Bool])?["SuccessfulExit"], false)
        XCTAssertEqual(plist["LimitLoadToSessionType"] as? String, "Aqua")
        XCTAssertEqual(plist["ProcessType"] as? String, "Interactive")
        XCTAssertEqual(plist["StandardErrorPath"] as? String, paths().log)
    }

    /// Grants follow the certificate, so the output says an upgrade keeps them.
    func testTheOutputNamesTheCertificateAndTheGrants() {
        let outcome = install()
        XCTAssertEqual(outcome.exitCode, 0, outcome.standardError)
        XCTAssertTrue(outcome.standardOutput.contains("\"mirroir serve local signing\""), outcome.standardOutput)
        XCTAssertTrue(outcome.standardOutput.contains("Always Allow"))
        XCTAssertTrue(outcome.standardOutput.contains("launchctl kickstart -k gui/$(id -u)/dev.mirroir.serve"))
        XCTAssertFalse(outcome.standardOutput.contains("tccutil"), "nothing to reset on a first install")
    }

    /// Grants given to an ad-hoc bundle stay pinned to its build hash, and
    /// toggling the switch keeps the pin (measured on macOS 26.5): they must be reset.
    func testReplacingAnAdHocBundleSaysToResetItsGrants() {
        let outcome = install(replacingAdHoc: true)
        XCTAssertEqual(outcome.exitCode, 0, outcome.standardError)
        XCTAssertTrue(outcome.standardOutput.contains("tccutil reset All dev.mirroir.serve"), outcome.standardOutput)
    }

    /// The arguments the agent runs must be ones `serve` accepts.
    func testTheAgentsArgumentsParseAsAServeCommandLine() throws {
        let job = InstallAgentCommand.plist(executable: "/x/mirroir-mcp", port: 9100, logPath: "/x/log")
        let arguments = try XCTUnwrap(job["ProgramArguments"] as? [String])
        XCTAssertEqual(arguments[1], ServeCommand.commandName)
        XCTAssertEqual(try ServeCommand.parseArguments(Array(arguments.dropFirst(2))).port, 9100)
    }

    func testThePlistNeverHoldsTheToken() throws {
        let outcome = install()
        XCTAssertEqual(outcome.exitCode, 0, outcome.standardError)
        let token = try ServeToken.load(path: paths().tokenFile)
        let plist = try String(contentsOfFile: paths().plist, encoding: .utf8)
        XCTAssertFalse(plist.contains(token))
        XCTAssertFalse(outcome.standardOutput.contains(token), "the token is not printed either")
        XCTAssertTrue(outcome.standardOutput.contains(paths().tokenFile), "only where it lives")
    }

    func testAnExistingTokenIsKept() throws {
        XCTAssertEqual(install().exitCode, 0)
        let first = try ServeToken.load(path: paths().tokenFile)
        XCTAssertEqual(install().exitCode, 0)
        XCTAssertEqual(try ServeToken.load(path: paths().tokenFile), first)
    }

    /// A token file `serve` would refuse fails the install, with the same message.
    func testAnUnusableExistingTokenFailsTheInstall() throws {
        try FileManager.default.createDirectory(atPath: directory + "/config", withIntermediateDirectories: true)
        try Data("short".utf8).write(to: URL(fileURLWithPath: paths().tokenFile))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths().tokenFile)

        let outcome = install()
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertTrue(outcome.standardError.contains("holds fewer than 32 characters"), outcome.standardError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths().plist),
                       "no agent is installed over a token it could not start with")
    }

    /// The agent runs the bundle's copy, so it outlives the npx cache it was installed from.
    func testAnAgentInstalledFromTheNpxCacheDoesNotDependOnIt() throws {
        let cache = directory + "/_npx/abc123/node_modules/mirroir-mcp/bin"
        try FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        let native = cache + "/mirroir-mcp-native"
        try FileManager.default.copyItem(atPath: paths().executable, toPath: native)
        let npx = paths(executable: native)
        let outcome = install(paths: npx)
        XCTAssertEqual(outcome.exitCode, 0, outcome.standardError)
        try FileManager.default.removeItem(atPath: directory + "/_npx")

        let plist = try String(contentsOfFile: npx.plist, encoding: .utf8)
        XCTAssertFalse(plist.contains("_npx"), "launchd never starts the cached copy")
        let job = try decode(Data(plist.utf8))
        let program = try XCTUnwrap((job["ProgramArguments"] as? [String])?.first)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: program), program)
    }

    func testPrintWritesNothing() throws {
        let outcome = install(printOnly: true)
        XCTAssertEqual(outcome.exitCode, 0)
        let plist = try decode(Data(outcome.standardOutput.utf8))
        XCTAssertEqual(plist["Label"] as? String, InstallAgentCommand.label)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory), ["bin"])
    }

    func testTheViewerFlagCreatesAPrivatePasswordAndRunsServeWithTheViewer() throws {
        let outcome = install(viewer: true)
        XCTAssertEqual(outcome.exitCode, 0, outcome.standardError)
        let password = try ViewerPassword.load(path: paths().viewerPasswordFile)
        XCTAssertEqual(password.count, ViewerPassword.length)
        var info = stat()
        XCTAssertEqual(stat(paths().viewerPasswordFile, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        let plist = try decode(try Data(contentsOf: URL(fileURLWithPath: paths().plist)))
        let arguments = try XCTUnwrap(plist["ProgramArguments"] as? [String])
        XCTAssertEqual(arguments.last, "--viewer")
        XCTAssertNotNil(try ServeCommand.parseArguments(Array(arguments.dropFirst(2))).viewer)
        XCTAssertFalse(outcome.standardOutput.contains(password), "the password is never printed")
        XCTAssertTrue(outcome.standardOutput.contains(paths().viewerPasswordFile))
    }

    func testWithoutTheViewerNoPasswordIsCreated() throws {
        XCTAssertEqual(install().exitCode, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths().viewerPasswordFile))
    }

    func testArguments() throws {
        XCTAssertEqual(try InstallAgentCommand.parseArguments([]),
                       InstallAgentConfig(port: ServeCommand.defaultPort, printOnly: false))
        XCTAssertEqual(try InstallAgentCommand.parseArguments(["--print", "--port", "9001"]),
                       InstallAgentConfig(port: 9001, printOnly: true))
        XCTAssertEqual(try InstallAgentCommand.parseArguments(["--viewer"]),
                       InstallAgentConfig(port: ServeCommand.defaultPort, printOnly: false, viewer: true))
        XCTAssertThrowsError(try InstallAgentCommand.parseArguments(["--port"])) {
            XCTAssertEqual($0 as? CLIArgumentError, .missingValue(flag: "--port"))
        }
    }

    /// An empty value is no value, for install-agent and for serve alike.
    func testAnEmptyOptionValueIsMissing() {
        XCTAssertThrowsError(try InstallAgentCommand.parseArguments(["--port", ""])) {
            XCTAssertEqual($0 as? CLIArgumentError, .missingValue(flag: "--port"))
        }
        XCTAssertThrowsError(try ServeCommand.parseArguments(["--token-file", ""])) {
            XCTAssertEqual($0 as? CLIArgumentError, .missingValue(flag: "--token-file"))
        }
    }

    func testPublicFlagsAreJudgedAsServeJudgesThemAndPassedThrough() throws {
        let config = try InstallAgentCommand.parseArguments(
            ["--public-url", "https://phone.example.com", "--public-port", "8443", "--tls-key", "/k/privkey.pem"])
        let publicMode = try XCTUnwrap(config.publicMode)
        XCTAssertEqual(publicMode.publicURL.origin, "https://phone.example.com")
        XCTAssertEqual(publicMode.port, 8443)
        XCTAssertEqual(publicMode.keyPath, "/k/privkey.pem")
        XCTAssertThrowsError(try InstallAgentCommand.parseArguments(["--public-url", "http://phone.example.com"]))
        XCTAssertThrowsError(try InstallAgentCommand.parseArguments(["--tls-cert", "/c.pem"]))

        let job = InstallAgentCommand.plist(executable: "/x/mirroir-mcp", port: 9100, logPath: "/x/log",
                                            publicMode: publicMode)
        let arguments = try XCTUnwrap(job["ProgramArguments"] as? [String])
        XCTAssertEqual(try ServeCommand.parseArguments(Array(arguments.dropFirst(2))).publicMode, publicMode,
                       "the agent runs exactly the public mode install-agent was given")
    }

    func testRelayFlagsAreJudgedAsServeJudgesThemAndPassedThrough() throws {
        let config = try InstallAgentCommand.parseArguments(
            ["--public-url", "https://abc123.relay.example", "--relay", "--relay-ca-file", "/ca/root.pem"])
        XCTAssertEqual(config.relay, RelayServe.Options(caFile: "/ca/root.pem"))
        XCTAssertNil(try InstallAgentCommand.parseArguments(["--public-url", "https://phone.example.com"]).relay)
        // serve refuses a relay without public mode, and a relay option without the relay: so does install-agent.
        XCTAssertThrowsError(try InstallAgentCommand.parseArguments(["--relay"])) {
            XCTAssertEqual($0 as? ServeArgumentError, .relayWithoutPublicURL)
        }
        XCTAssertThrowsError(try InstallAgentCommand.parseArguments(
            ["--public-url", "https://abc123.relay.example", "--relay-ca-file", "/ca/root.pem"]))
        XCTAssertThrowsError(try InstallAgentCommand.parseArguments(["--relay-ca-file"]))

        let job = InstallAgentCommand.plist(executable: "/x/mirroir-mcp", port: 9100, logPath: "/x/log",
                                            publicMode: config.publicMode, relay: config.relay)
        let arguments = try XCTUnwrap(job["ProgramArguments"] as? [String])
        XCTAssertEqual(Array(arguments.suffix(3)), ["--relay", "--relay-ca-file", "/ca/root.pem"])
        let served = try ServeCommand.parseArguments(Array(arguments.dropFirst(2)))
        XCTAssertEqual(served.relay, config.relay, "the agent holds exactly the tunnel install-agent was given")
        XCTAssertEqual(served.publicMode, config.publicMode)

        let withoutCA = InstallAgentCommand.relayArguments(RelayServe.Options(caFile: nil))
        XCTAssertEqual(withoutCA, ["--relay"])
        XCTAssertEqual(InstallAgentCommand.relayArguments(nil), [])
    }

    func testARelayIsExplainedWhetherAFlagOrTheSettingsTurnItOn() throws {
        let keyPath = directory + "/config/tls/privkey.pem"
        let parsed = try InstallAgentCommand.parseArguments(
            ["--public-url", "https://abc123.relay.example", "--tls-key", keyPath, "--relay"])
        var outcome = InstallAgentCommand.install(config: parsed, paths: paths(), sign: signed,
                                                  isAdHocSigned: { _ in false }, viewerSetting: false)
        XCTAssertEqual(outcome.exitCode, 0, outcome.standardError)
        for expected in ["Relay: the agent also holds a tunnel", "mirroir-mcp relay enroll", "relay status"] {
            XCTAssertTrue(outcome.standardOutput.contains(expected), "missing \(expected)")
        }
        var plist = try decode(try Data(contentsOf: URL(fileURLWithPath: paths().plist)))
        XCTAssertTrue((plist["ProgramArguments"] as? [String])?.contains("--relay") ?? false)

        let plain = InstallAgentConfig(port: 8765, printOnly: false)
        outcome = InstallAgentCommand.install(config: plain, paths: paths(), sign: signed,
                                              isAdHocSigned: { _ in false }, viewerSetting: false,
                                              publicSetting: parsed.publicMode, relaySetting: true)
        XCTAssertTrue(outcome.standardOutput.contains("Relay: the agent also holds a tunnel"))
        plist = try decode(try Data(contentsOf: URL(fileURLWithPath: paths().plist)))
        XCTAssertFalse((plist["ProgramArguments"] as? [String])?.contains("--relay") ?? true,
                       "the settings turn it on; the plist is not given the flag twice")

        outcome = InstallAgentCommand.install(config: plain, paths: paths(), sign: signed,
                                              isAdHocSigned: { _ in false }, viewerSetting: false)
        XCTAssertFalse(outcome.standardOutput.contains("Relay:"))
    }

    func testPublicModeInstructionsNameEveryStep() throws {
        let keyPath = directory + "/config/tls/privkey.pem"
        let publicMode = try XCTUnwrap(try InstallAgentCommand.parseArguments(
            ["--public-url", "https://phone.example.com", "--tls-key", keyPath]).publicMode)
        let config = InstallAgentConfig(port: 8765, printOnly: false, viewer: true, publicMode: publicMode)
        let outcome = InstallAgentCommand.install(config: config, paths: paths(), sign: signed,
                                                  isAdHocSigned: { _ in false }, viewerSetting: false)
        XCTAssertEqual(outcome.exitCode, 0, outcome.standardError)
        let text = outcome.standardOutput
        for expected in ["https://phone.example.com/mcp", "mirroir-mcp auth approve", "forward TCP 443",
                         "--deploy-hook", "-m 0600", "auth client add", "https://phone.example.com/viewer/"] {
            XCTAssertTrue(text.contains(expected), "missing \(expected) in \(text)")
        }
        let plist = try decode(try Data(contentsOf: URL(fileURLWithPath: paths().plist)))
        XCTAssertTrue((plist["ProgramArguments"] as? [String])?.contains("--public-url") ?? false)
        let keyDirectory = try FileManager.default.attributesOfItem(atPath: directory + "/config/tls")
        XCTAssertEqual((keyDirectory[.posixPermissions] as? NSNumber)?.intValue, 0o700,
                       "the key's directory exists, changeable by the user alone")
    }

    /// Public mode set in settings.json runs without a flag, so its steps are printed too.
    func testPublicModeFromTheSettingsIsExplainedButNotWrittenIntoThePlist() throws {
        let publicMode = try XCTUnwrap(try InstallAgentCommand.parseArguments(
            ["--public-url", "https://phone.example.com", "--tls-key", directory + "/config/tls/privkey.pem"]).publicMode)
        let outcome = InstallAgentCommand.install(
            config: InstallAgentConfig(port: 8765, printOnly: false), paths: paths(), sign: signed,
            isAdHocSigned: { _ in false }, viewerSetting: false, publicSetting: publicMode)
        XCTAssertEqual(outcome.exitCode, 0, outcome.standardError)
        XCTAssertTrue(outcome.standardOutput.contains("https://phone.example.com/mcp"), outcome.standardOutput)
        let plist = try decode(try Data(contentsOf: URL(fileURLWithPath: paths().plist)))
        XCTAssertFalse((plist["ProgramArguments"] as? [String])?.contains("--public-url") ?? true)
    }

    func testTheInvokedPathIsAbsolute() {
        XCTAssertTrue(InstallAgentCommand.invokedExecutablePath().hasPrefix("/"))
    }
}
