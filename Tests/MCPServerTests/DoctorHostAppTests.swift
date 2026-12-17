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
// ABOUTME: Tests doctor's permission hints (the host app that holds the grant, the pane link, the restart rule)
// ABOUTME: and its screen-read verdicts; responsible processes are fixed paths, the screen is a describe result.

import CoreGraphics
import HelperLib
import XCTest
@testable import mirroir_mcp

final class DoctorHostAppTests: XCTestCase {

    // MARK: - HostApp

    /// Measured: an npx server started from an iTerm shell is answered for by iTerm.
    func testAnAppThatAnswersForTheServerHoldsTheGrant() {
        let grantee = HostApp.grantee(responsiblePath: "/Applications/iTerm.app/Contents/MacOS/iTerm2",
                                      isSelf: false, bundleID: { _ in "com.googlecode.iterm2" })
        XCTAssertEqual(grantee, .app(name: "iTerm", bundleID: "com.googlecode.iterm2"))
    }

    func testANestedHelperResolvesToTheAppThatShipsIt() {
        let helper = "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"
        XCTAssertEqual(HostApp.bundlePath(executable: helper), "/Applications/Claude.app")
        XCTAssertEqual(HostApp.grantee(responsiblePath: helper, isSelf: false, bundleID: { _ in nil }),
                       .app(name: "Claude"))
    }

    /// Claude Code inside the Claude app runs from its own claude.app under
    /// Application Support, which the panes list beside "Claude"; reported by a
    /// user of another iPhone Mirroring tool (phone-harness#17) and present on
    /// this Mac at that path.
    func testClaudeCodesOwnAppIsNamedWithWhereItIs() {
        let app = "/Users/u/Library/Application Support/Claude/claude-code/2.1.330/4262a1273231/claude.app"
        let grantee = HostApp.grantee(responsiblePath: app + "/Contents/MacOS/claude", isSelf: false,
                                      bundleID: { $0 == app ? "com.anthropic.claude-code" : nil })
        XCTAssertEqual(grantee, .app(name: "claude", bundleID: "com.anthropic.claude-code", location: app))
    }

    func testOnlyAnAppOutsideTheApplicationsFoldersGetsALocation() {
        XCTAssertNil(HostApp.unusualLocation("/Applications/iTerm.app", home: "/Users/u"))
        XCTAssertNil(HostApp.unusualLocation("/System/Applications/Utilities/Terminal.app", home: "/Users/u"))
        XCTAssertEqual(HostApp.unusualLocation("/Users/u/Library/Application Support/X/x.app", home: "/Users/u"),
                       "~/Library/Application Support/X/x.app")
        XCTAssertEqual(HostApp.unusualLocation("/opt/tools/x.app", home: "/Users/u"), "/opt/tools/x.app")
    }

    /// Measured: Claude starts its servers through a disclaiming helper, so
    /// each server answers for itself and the panes list the binary.
    func testABareServerThatAnswersForItselfIsNamedByItsBinary() {
        let grantee = HostApp.grantee(responsiblePath: "/opt/homebrew/bin/mirroir-mcp", isSelf: true)
        XCTAssertEqual(grantee, .server(name: "mirroir-mcp"))
    }

    func testTheExtensionServerIsNamedByItsBundle() {
        let path = "/Users/u/Library/Application Support/Claude/Claude Extensions/mirroir-mcp/server/"
            + "mirroir-mcp.app/Contents/MacOS/mirroir-mcp"
        XCTAssertEqual(HostApp.grantee(responsiblePath: path, isSelf: true), .server(name: "mirroir-mcp"))
    }

    func testAResponsibleProcessOutsideAnyAppNamesNone() {
        XCTAssertNil(HostApp.grantee(responsiblePath: "/usr/sbin/sshd", isSelf: false))
    }

    /// The running test process answers to some process; the private call resolves.
    func testTheResponsibilityCallResolvesForThisProcess() {
        XCTAssertNotNil(HostApp.responsiblePID(of: getpid()))
    }

    // MARK: - PermissionGuidance

    func testScreenRecordingNamesTheAppThePaneAndTheRestart() {
        let hint = PermissionGuidance.hint(.screenRecording, grantee: .app(name: "iTerm"))
        XCTAssertEqual(hint, "Open System Settings > Privacy & Security > Screen Recording "
            + "(open \"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture\") "
            + "and turn on \"iTerm\". Then quit and reopen \"iTerm\": Screen Recording takes effect "
            + "only after a restart. If it is already on and still fails, macOS may be keeping an old refusal: "
            + "select it, remove it with the − button, then add it and turn it on again.")
    }

    /// A "Don't Allow" answer survives turning the switch off and on; the
    /// reset command needs the bundle identifier, so it is given when known.
    func testAKnownBundleGetsTheResetCommandForItsPane() {
        let iTerm = HostApp.Grantee.app(name: "iTerm", bundleID: "com.googlecode.iterm2")
        XCTAssertTrue(PermissionGuidance.hint(.screenRecording, grantee: iTerm)
            .hasSuffix("(or run: tccutil reset ScreenCapture com.googlecode.iterm2)."))
        XCTAssertTrue(PermissionGuidance.hint(.accessibility, grantee: iTerm)
            .hasSuffix("(or run: tccutil reset Accessibility com.googlecode.iterm2)."))
        XCTAssertTrue(PermissionGuidance.hint(.accessibility, grantee: .serveAgent)
            .hasSuffix("(or run: tccutil reset Accessibility \(ServeAppBundle.identifier))."))
    }

    func testAnAppOutsideTheApplicationsFoldersIsPointedToByItsPath() {
        let claude = HostApp.Grantee.app(name: "claude", bundleID: "com.anthropic.claude-code",
                                         location: "~/Library/Application Support/Claude/claude-code/2.1.330/a/claude.app")
        let hint = PermissionGuidance.hint(.accessibility, grantee: claude)
        XCTAssertTrue(hint.contains("and turn on \"claude\", the app at "
            + "~/Library/Application Support/Claude/claude-code/2.1.330/a/claude.app: the list can show another "
            + "app with a similar name. If it is not listed, add it with the + button "
            + "(press Cmd+Shift+G and paste that path)."), hint)
    }

    /// Under launchd the serve agent's own bundle holds the grants, and it
    /// restarts through launchctl, not by quitting an app.
    func testTheServeAgentIsNamedAndRestartedThroughLaunchctl() {
        let path = "/Users/u/.mirroir-mcp/mirroir serve.app/Contents/MacOS/mirroir serve"
        let grantee = HostApp.grantee(responsiblePath: path, isSelf: true)
        XCTAssertEqual(grantee, .serveAgent)
        let hint = PermissionGuidance.hint(.screenRecording, grantee: grantee)
        XCTAssertTrue(hint.contains("turn on \"mirroir serve\""), hint)
        XCTAssertTrue(hint.contains("launchctl kickstart -k gui/$(id -u)/dev.mirroir.serve"), hint)
        XCTAssertFalse(hint.contains("quit and reopen"), hint)
    }

    func testAServerThatAnswersForItselfIsTurnedOnAndRestartedWithItsClient() {
        let hint = PermissionGuidance.hint(.screenRecording, grantee: .server(name: "mirroir-mcp"))
        XCTAssertTrue(hint.contains("turn on \"mirroir-mcp\""), hint)
        XCTAssertTrue(hint.contains("add it with the + button"), hint)
        XCTAssertTrue(hint.contains("quit and reopen the app that started mirroir-mcp"), hint)
        XCTAssertFalse(hint.contains("\"Claude\""), hint)
    }

    func testAccessibilityNeedsNoRestartAndAnUnknownHostIsDescribed() {
        let hint = PermissionGuidance.hint(.accessibility, grantee: nil)
        XCTAssertTrue(hint.contains("Privacy_Accessibility"), hint)
        XCTAssertTrue(hint.contains("the app that runs mirroir-mcp"), hint)
        XCTAssertFalse(hint.contains("restart"), hint)
    }

    func testTheAccessibilityPaneIsNamedAsEachMacOSNamesIt() {
        let names: [(major: Int, minor: Int, name: String)] = [
            (15, 6, "Accessibility"), (26, 6, "Accessibility"),
            (27, 0, "Device Control and Data Access"), (27, 2, "Device Control and Data Access"),
            (27, 3, "System & App Protection Override"), (28, 0, "System & App Protection Override"),
        ]
        for (major, minor, name) in names {
            let macOS = WindowInputPolicy.MacOSVersion(major: major, minor: minor)
            let hint = PermissionGuidance.hint(.accessibility, grantee: .app(name: "iTerm"), macOS: macOS)
            XCTAssertTrue(hint.hasPrefix("Open System Settings > Privacy & Security > \(name) (open"), hint)
            XCTAssertEqual(PermissionGuidance.Pane.screenRecording.settingsName(on: macOS), "Screen Recording")
        }
    }

    /// From macOS 27.3 the app is added by hand and macOS asks what it may control.
    func testFromMacOS273TheHintSaysHowToAddTheAppAndLinksApplesGuide() {
        let before = PermissionGuidance.hint(.accessibility, grantee: .app(name: "iTerm"),
                                             macOS: .init(major: 27, minor: 2))
        XCTAssertFalse(before.contains(PermissionGuidance.overrideGuideURL), before)
        let hint = PermissionGuidance.hint(.accessibility, grantee: .app(name: "iTerm"),
                                           macOS: .init(major: 27, minor: 3))
        XCTAssertTrue(hint.contains("with the + button"), hint)
        XCTAssertTrue(hint.contains(PermissionGuidance.overrideGuideURL), hint)
        let screen = PermissionGuidance.hint(.screenRecording, grantee: .app(name: "iTerm"),
                                             macOS: .init(major: 27, minor: 3))
        XCTAssertFalse(screen.contains(PermissionGuidance.overrideGuideURL), screen)
    }

    // MARK: - DoctorCaptureCheck

    private let size = CGSize(width: 410, height: 898)

    private func screen(_ texts: [String], blank: Bool = false,
                        failure: String? = nil) -> ScreenDescriber.DescribeResult {
        ScreenDescriber.DescribeResult(
            elements: texts.map { TapPoint(text: $0, tapX: 10, tapY: 10, confidence: 0.9) },
            screenshotBase64: "", ocrFailure: failure, screenBlank: blank)
    }

    func testAReadableScreenPassesWithItsSizeAndBoxCount() {
        let check = DoctorCaptureCheck.verdict(screen(["Météo", "Montréal"]), windowSize: size, grantee: .app(name: "iTerm"))
        XCTAssertEqual(check.status, .passed)
        XCTAssertEqual(check.detail, "capture ok 410x898, OCR 2 boxes")
        XCTAssertNil(check.fixHint)
    }

    func testNoFrameMeansTheGrantNeedsARestart() {
        let check = DoctorCaptureCheck.verdict(nil, windowSize: size, grantee: .app(name: "iTerm"))
        XCTAssertEqual(check.status, .failed)
        XCTAssertTrue(check.fixHint?.contains("quit and reopen \"iTerm\"") ?? false, check.fixHint ?? "")
    }

    func testNoFrameNamesWhyTheCaptureReturnedNothing() {
        let check = DoctorCaptureCheck.verdict(nil, windowSize: size, grantee: nil,
                                               miss: .targetNotInFront(.captureError))
        XCTAssertEqual(check.detail, "no frame captured: "
            + CaptureMiss.targetNotInFront(.captureError).explanation)
    }

    func testABlankFrameFailsAndAnEmptyScreenOnlyWarns() {
        XCTAssertEqual(DoctorCaptureCheck.verdict(screen([], blank: true), windowSize: size,
                                                  grantee: nil).status, .failed)
        XCTAssertEqual(DoctorCaptureCheck.verdict(screen([]), windowSize: size, grantee: nil).status,
                       .warned)
    }

    func testABrokenRecognizerIsNotReportedAsAnEmptyScreen() {
        let check = DoctorCaptureCheck.verdict(screen([], failure: "Vision request failed"),
                                               windowSize: size, grantee: nil)
        XCTAssertEqual(check.status, .failed)
        XCTAssertTrue(check.detail.contains("OCR failed: Vision request failed"), check.detail)
    }
}
