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
// ABOUTME: Tests for AgentLaunch and `install-agent --start`: the launchctl command lines, the bootout-then-bootstrap
// ABOUTME: order with its bounded wait, the refusals, and the relay configuration the terminal app installs.

import XCTest
@testable import mirroir_mcp

/// launchctl played by a closure, recording each command line. A double: launchctl changes the
/// login session of whoever runs the tests.
final class ScriptedLaunchctl: LaunchctlRunning, @unchecked Sendable {
    // @unchecked Sendable: `log` is guarded by `lock`.
    private let lock = NSLock()
    private var log: [[String]] = []
    private let answer: @Sendable ([String], Int) -> LaunchctlResult

    init(answer: @escaping @Sendable ([String], Int) -> LaunchctlResult) { self.answer = answer }

    var calls: [[String]] { lock.withLock { log } }

    func run(_ arguments: [String]) -> LaunchctlResult {
        let index = lock.withLock { () -> Int in
            log.append(arguments)
            return log.count - 1
        }
        return answer(arguments, index)
    }
}

final class AgentLaunchTests: XCTestCase {

    private let plist = "/Users/ada/Library/LaunchAgents/dev.mirroir.serve.plist"

    func testTheCommandLines() {
        XCTAssertEqual(AgentLaunch.printArguments(label: "dev.mirroir.serve", uid: 501),
                       ["print", "gui/501/dev.mirroir.serve"])
        XCTAssertEqual(AgentLaunch.bootoutArguments(label: "dev.mirroir.serve", uid: 501),
                       ["bootout", "gui/501/dev.mirroir.serve"])
        XCTAssertEqual(AgentLaunch.bootstrapArguments(plist: plist, uid: 501), ["bootstrap", "gui/501", plist])
    }

    func testAnAgentNotLoadedIsBootstrapped() throws {
        let launchctl = ScriptedLaunchctl { arguments, _ in
            LaunchctlResult(status: arguments.first == "print" ? 113 : 0, output: "")
        }
        try AgentLaunch.start(plist: plist, uid: 501, launchctl: launchctl, sleep: { _ in })
        XCTAssertEqual(launchctl.calls, [["print", "gui/501/dev.mirroir.serve"], ["bootstrap", "gui/501", plist]])
    }

    func testALoadedAgentIsBootedOutAndWaitedForFirst() throws {
        // Loaded at the first two prints, gone at the third.
        let launchctl = ScriptedLaunchctl { arguments, index in
            LaunchctlResult(status: arguments.first == "print" && index < 3 ? 0 : arguments.first == "print" ? 113 : 0,
                            output: "")
        }
        var slept: [TimeInterval] = []
        try AgentLaunch.start(plist: plist, uid: 501, launchctl: launchctl, sleep: { slept.append($0) })
        XCTAssertEqual(launchctl.calls.map(\.first), ["print", "bootout", "print", "print", "bootstrap"])
        XCTAssertEqual(slept, [AgentLaunch.unloadCheckInterval])
    }

    func testAnAgentThatNeverUnloadsIsNotBootstrappedOverItself() {
        let launchctl = ScriptedLaunchctl { arguments, _ in
            LaunchctlResult(status: 0, output: arguments.first == "bootout" ? "Boot-out failed: 5" : "")
        }
        XCTAssertThrowsError(try AgentLaunch.start(plist: plist, uid: 501, launchctl: launchctl, sleep: { _ in })) {
            XCTAssertEqual($0 as? AgentLaunch.Failure,
                           .stillLoaded(label: "dev.mirroir.serve", output: "Boot-out failed: 5"))
        }
        XCTAssertFalse(launchctl.calls.contains { $0.first == "bootstrap" })
        XCTAssertEqual(launchctl.calls.filter { $0.first == "print" }.count, 1 + AgentLaunch.unloadChecks)
    }

    func testAFailedBootstrapSaysWhatLaunchctlSaid() {
        let launchctl = ScriptedLaunchctl { arguments, _ in
            arguments.first == "print" ? LaunchctlResult(status: 113, output: "")
                : LaunchctlResult(status: 5, output: "Bootstrap failed: 5: Input/output error")
        }
        XCTAssertThrowsError(try AgentLaunch.start(plist: plist, uid: 501, launchctl: launchctl, sleep: { _ in })) {
            XCTAssertEqual($0 as? AgentLaunch.Failure,
                           .bootstrapFailed(status: 5, output: "Bootstrap failed: 5: Input/output error"))
        }
    }

    func testStartIsAnInstallAgentOptionThatPrintRefuses() throws {
        XCTAssertTrue(try InstallAgentCommand.parseArguments(["--start"]).start)
        XCTAssertFalse(try InstallAgentCommand.parseArguments([]).start)
        XCTAssertThrowsError(try InstallAgentCommand.parseArguments(["--start", "--print"]))
    }

    func testTheRelayConfigurationIsWhatTheCommandLineWouldSay() throws {
        let acme = ACMECertificateManager.Options(directoryURL: "https://acme.test/dir", contact: "ada@example.com",
                                                  caFile: "/tmp/pebble.pem")
        let config = try InstallAgentCommand.relayConfig(hostname: "h.relay.mirroir.dev", caFile: nil, acme: acme)
        XCTAssertTrue(config.start)
        XCTAssertEqual(config.publicMode?.publicURL.origin, "https://h.relay.mirroir.dev")
        XCTAssertEqual(config.relay?.certificate, acme)
        XCTAssertEqual(config, try InstallAgentCommand.parseArguments([
            "--public-url", "https://h.relay.mirroir.dev", "--relay", "--start", "--acme-agree-tos",
            "--acme-directory", "https://acme.test/dir", "--acme-email", "ada@example.com",
            "--acme-ca-file", "/tmp/pebble.pem",
        ]))
        XCTAssertNil(try InstallAgentCommand.relayConfig(hostname: "h.relay.mirroir.dev", caFile: nil, acme: nil)
            .relay?.certificate, "no ACME without the terms accepted")
    }

    func testInstallAndStartStartsOnlyWhatItInstalled() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let paths = InstallAgentPaths(executable: "/nonexistent/mirroir-mcp", bundle: directory + "/Mirroir.app",
                                      plist: directory + "/agent.plist", tokenFile: directory + "/token",
                                      viewerPasswordFile: directory + "/viewer", log: directory + "/serve.log")
        let launchctl = ScriptedLaunchctl { _, _ in LaunchctlResult(status: 0, output: "") }
        let failed = InstallAgentCommand.installAndStart(
            config: try InstallAgentCommand.parseArguments(["--start"]), paths: paths, sign: { _ in nil },
            publicSetting: nil, relaySetting: false, launchctl: launchctl)
        XCTAssertEqual(failed.exitCode, 1, "the binary to copy is missing: \(failed.standardError)")
        XCTAssertEqual(launchctl.calls, [], "nothing is started after a failed install")
    }
}
