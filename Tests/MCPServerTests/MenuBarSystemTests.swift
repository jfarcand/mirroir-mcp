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
// ABOUTME: Tests for what the menu bar app changes: the relay switch's agent, the login item, the bundle and pairing again.
// ABOUTME: Files go to a temporary folder and the console runs on the test harness: nothing real is touched.

import Foundation
import XCTest
@testable import mirroir_mcp

final class MenuBarSystemTests: XCTestCase {

    private let host = "k7m2.relay.mirroir.dev"
    private let acme = ACMECertificateManager.Options(directoryURL: "https://acme.example/directory", contact: nil,
                                                      caFile: nil)

    private func arguments(_ config: InstallAgentConfig) throws -> [String] {
        try XCTUnwrap(InstallAgentCommand.plist(executable: "/x/mirroir serve", port: config.port, logPath: "/x/log",
                                                viewer: config.viewer, publicMode: config.publicMode,
                                                relay: config.relay)["ProgramArguments"] as? [String])
    }

    func testOffThenOnKeepsThePortAndTheViewer() throws {
        let start = ["/x/mirroir serve", "serve", "--port", "9123", "--viewer"]
        let on = try arguments(RelaySwitch.config(on: true, arguments: start, hostname: host, acme: acme))
        XCTAssertTrue(on.contains("--relay") && on.contains("--viewer") && on.contains("9123"))
        XCTAssertTrue(on.contains("https://\(host)"))
        let off = try arguments(RelaySwitch.config(on: false, arguments: on, hostname: host, acme: acme))
        XCTAssertEqual(off, start)
        XCTAssertEqual(try arguments(RelaySwitch.config(on: true, arguments: off, hostname: host, acme: acme)), on)
    }

    func testOffKeepsAPublicNameOfTheOwners() throws {
        let own = ["/x/mirroir serve", "serve", "--port", "9123", "--public-url", "https://phone.example.com"]
        let off = try RelaySwitch.config(on: false, arguments: own, hostname: host, acme: acme)
        XCTAssertEqual(off.publicMode?.publicURL.host, "phone.example.com")
        XCTAssertNil(off.relay)
    }

    func testOnRefusesToReplaceTheOwnersPublicName() {
        let own = ["/x/mirroir serve", "serve", "--port", "9123", "--public-url", "https://phone.example.com"]
        XCTAssertThrowsError(try RelaySwitch.config(on: true, arguments: own, hostname: host, acme: acme)) {
            XCTAssertEqual($0 as? RelaySwitch.Failure, .ownAddress("phone.example.com",
                                                                     install: "mirroir-mcp install-agent --port 9123 --start"))
        }
    }

    func testAnAgentWithItsOwnCertificateRestartsUnchangedAndIsNotTurnedOff() throws {
        let own = ["/x/mirroir serve", "serve", "--port", "9123", "--public-url", "https://\(host)", "--public-port", "8443",
                   "--tls-cert", "/own/cert.pem", "--tls-key", "/own/key.pem", "--relay"]
        XCTAssertEqual(try arguments(RelaySwitch.config(on: true, arguments: own, hostname: host, acme: acme)), own)
        XCTAssertThrowsError(try RelaySwitch.config(on: false, arguments: own, hostname: host, acme: acme)) {
            XCTAssertEqual($0 as? RelaySwitch.Failure,
                           .ownOptions(install: "mirroir-mcp install-agent --port 9123 --start"))
        }
    }

    func testAnAgentOfAnEarlierPairingIsNotOnAndGetsTheNewName() throws {
        let old = try arguments(RelaySwitch.config(on: true, arguments: ["x", "serve", "--port", "9123"],
                                                   hostname: "old.relay.mirroir.dev", acme: acme))
        XCTAssertTrue(RelaySwitch.isOn(arguments: old, hostname: "old.relay.mirroir.dev", setting: false))
        XCTAssertFalse(RelaySwitch.isOn(arguments: old, hostname: host, setting: false))
        let new = try arguments(RelaySwitch.config(on: true, arguments: old, hostname: host, acme: acme))
        XCTAssertTrue(new.contains("https://\(host)") && new.contains("9123"))
        XCTAssertFalse(new.contains("https://old.relay.mirroir.dev"))
    }

    func testTheSettingAloneCountsAsOn() {
        let plain = ["x", "serve", "--port", "9123"]
        XCTAssertTrue(RelaySwitch.isOn(arguments: plain, hostname: host, setting: true))
        XCTAssertFalse(RelaySwitch.isOn(arguments: plain, hostname: host, setting: false))
        XCTAssertFalse(RelaySwitch.isOn(arguments: nil, hostname: host, setting: true))
    }

    /// settings.json can turn on what the agent's arguments do not say: serve's own reading decides.
    func testWhatSettingsAddToTheAgentCounts() throws {
        let plain = ["x", "serve", "--port", "9123"]
        func serving(_ name: String, relay: RelayServe.Options?) throws -> ServeConfig {
            ServeConfig(port: 9123, tokenFile: "/t", allowedOrigins: [], viewer: nil,
                        publicMode: .init(publicURL: try PublicURL("https://\(name)"), port: 443,
                                          certificatePath: "/own/c", keyPath: "/own/k"), relay: relay)
        }
        let own = try serving(host, relay: .init(caFile: nil, certificate: nil))
        let kept = try RelaySwitch.config(on: true, arguments: plain, hostname: host, acme: acme, serve: { _ in own })
        XCTAssertNil(kept.relay?.certificate, "a restart agrees to no terms")
        XCTAssertEqual(kept.publicMode, own.publicMode)
        let elsewhere = try serving("phone.example.com", relay: nil)
        XCTAssertThrowsError(try RelaySwitch.config(on: true, arguments: plain, hostname: host, acme: acme,
                                                    serve: { _ in elsewhere }))
    }

    func testAnOptionAddedByHandIsNotLost() {
        XCTAssertThrowsError(try RelaySwitch.config(on: true, arguments: ["x", "serve", "--allow-origin", "https://a.example"],
                                                    hostname: host, acme: acme)) {
            guard case .ownPlist(let problem)? = $0 as? RelaySwitch.Failure else { return XCTFail("\($0)") }
            XCTAssertTrue(problem.contains("--allow-origin"))
        }
    }

    func testOnWithNoAgentInstallsOneAndOffRefuses() throws {
        XCTAssertNotNil(try RelaySwitch.config(on: true, arguments: nil, hostname: host, acme: acme).relay)
        XCTAssertThrowsError(try RelaySwitch.config(on: false, arguments: nil, hostname: host, acme: acme)) {
            XCTAssertEqual($0 as? RelaySwitch.Failure, .noAgent)
        }
    }

    func testTheLoginItemOpensTheAppAndIsRemoved() throws {
        let folder = NSTemporaryDirectory() + "menubar-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let path = folder + "/LaunchAgents/login.plist"
        let app = "/Applications/mirroir.app"
        XCTAssertFalse(MenuBarLoginItem.isOn(appPath: app, plist: path))
        for passing in ["/Volumes/mirroir/mirroir.app", "/private/var/folders/x/AppTranslocation/y/d/mirroir.app"] {
            XCTAssertThrowsError(try MenuBarLoginItem.set(true, appPath: passing, plist: path))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        try MenuBarLoginItem.set(true, appPath: "/Applications/mirroir.app", plist: path)
        XCTAssertTrue(MenuBarLoginItem.isOn(appPath: app, plist: path))
        XCTAssertFalse(MenuBarLoginItem.isOn(appPath: "/Applications/Moved/mirroir.app", plist: path))
        XCTAssertEqual(DoctorViewerCheck.agentArguments(plistPath: path), ["/usr/bin/open", "/Applications/mirroir.app"])
        try MenuBarLoginItem.set(false, appPath: "/Applications/mirroir.app", plist: path)
        XCTAssertFalse(MenuBarLoginItem.isOn(appPath: app, plist: path))
        XCTAssertNoThrow(try MenuBarLoginItem.set(false, appPath: "/Applications/mirroir.app", plist: path))
    }

    func testOnlyTheAppBundleWithNoArgumentsOpensTheMenuBarApp() throws {
        let menuBar = try BundleAppCommand.parseArguments(["--app", "/x/mirroir.app", "--menu-bar"]).spec
        XCTAssertEqual(menuBar, .menuBar)
        XCTAssertEqual(try BundleAppCommand.parseArguments(["--app", "/x/y.app"]).spec, .extensionServer)
        XCTAssertTrue(MenuBarApp.isAppLaunch(bundleIdentifier: menuBar.identifier, arguments: []))
        XCTAssertFalse(MenuBarApp.isAppLaunch(bundleIdentifier: menuBar.identifier, arguments: ["doctor"]))
        XCTAssertFalse(MenuBarApp.isAppLaunch(bundleIdentifier: ServeAppBundle.Spec.extensionServer.identifier, arguments: []))
        XCTAssertFalse(MenuBarApp.isAppLaunch(bundleIdentifier: nil, arguments: []))
    }

    func testARevokedTunnelIsToldFromOneThatOnlyStopped() {
        let revoked = "tunnel stopped and will not reconnect: "
            + RelayReconnectPolicy.StopReason.deviceRevoked.explanation
        let stoppedAt = Date(timeIntervalSince1970: 1_000_000)
        let before = stoppedAt.addingTimeInterval(-1)
        func state(_ phase: RelayTunnelState.Phase, _ detail: String) -> RelayTunnelState {
            RelayTunnelState(phase: phase, detail: detail, at: stoppedAt, pid: 1)
        }
        func loss(_ phase: RelayTunnelState.Phase, _ detail: String, enrolledAt: Date) -> MenuBarFacts.PairingLoss? {
            MenuBarSystem.pairingLoss(state(phase, detail), enrolledAt: enrolledAt)
        }
        XCTAssertEqual(loss(.stopped, revoked, enrolledAt: before), .revoked)
        XCTAssertNil(loss(.stopped, revoked, enrolledAt: stoppedAt.addingTimeInterval(1)), "the word of an earlier pairing")
        for reason in [RelayReconnectPolicy.StopReason.authFailed, .keyFailed] {
            XCTAssertEqual(loss(.stopped, "tunnel stopped: " + reason.explanation, enrolledAt: before), .keyRefused)
        }
        XCTAssertNil(loss(.stopped, "tunnel stopped", enrolledAt: before))
        XCTAssertNil(loss(.up, revoked, enrolledAt: before))
        XCTAssertNil(MenuBarSystem.pairingLoss(nil, enrolledAt: before))
    }

    /// An enrolled Mac whose agent runs goes to the panel; asked to pair again, it pairs with a new key first.
    func testPairingAgainAsksForANewKeyOnAnEnrolledMac() {
        let harness = ConsoleHarness()
        harness.set {
            $0.enrolment = ConsoleHarness.enrolled(at: $0.clock)
            $0.agentInstalled = true
        }
        let display = ScriptedConsoleDisplay([.on(.confirm, .confirmYes), .on(.terms, .acceptTerms), .on(.connect, .none)])
        XCTAssertEqual(RelayConsole(dependencies: harness.dependencies(), pairsAgain: true).run(on: display), 0)
        XCTAssertFalse(display.timedOut)
        XCTAssertEqual(harness.newKeys, [true])
        XCTAssertEqual(harness.installs, [ConsoleHarness.hostname])
    }

    func testTheDisplayHandsOverFramesAndClicks() throws {
        let frames = FrameBox()
        let display = MenuBarDisplay { frames.add($0) }
        try display.draw(try RelayConsoleSnapshot(screen: .connect).json())
        XCTAssertEqual(frames.all.map(\.screen), [.connect])
        XCTAssertEqual(display.nextAction(timeout: 0.01), .none)
        display.send(.confirmYes)
        display.send(.quit)
        XCTAssertEqual(display.nextAction(timeout: 1), .confirmYes)
        XCTAssertEqual(display.nextAction(timeout: 1), .quit)
    }
}

/// The frames a display handed over.
private final class FrameBox: @unchecked Sendable {
    // @unchecked Sendable: `frames` is guarded by `lock`.
    private let lock = NSLock()
    private var frames: [RelayConsoleSnapshot] = []
    func add(_ frame: RelayConsoleSnapshot) { lock.withLock { frames.append(frame) } }
    var all: [RelayConsoleSnapshot] { lock.withLock { frames } }
}
