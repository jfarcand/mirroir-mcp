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
// ABOUTME: Tests for the display-crop fallback, check_health's capture line and the missing-input-grant warning.
// ABOUTME: Covers mirroir-mcp#99: a window capture that returns nothing with Screen Recording granted.

import CoreGraphics
import HelperLib
import XCTest
@testable import mirroir_mcp

final class WindowDisplayCropTests: XCTestCase {

    private let laptop = CGRect(x: 0, y: 0, width: 1710, height: 1107)
    private let leftMonitor = CGRect(x: -2560, y: -300, width: 2560, height: 1440)

    func testAWindowOnTheMainDisplayKeepsItsFrame() {
        let window = CGRect(x: 1001, y: 31, width: 387, height: 849)

        let crop = WindowDisplayCrop.locate(windowFrame: window, displayFrames: [laptop, leftMonitor])

        XCTAssertEqual(crop, WindowDisplayCrop(displayIndex: 0, sourceRect: window))
    }

    func testAWindowOnAnotherDisplayIsPlacedFromThatDisplaysOrigin() {
        let window = CGRect(x: -2000, y: -100, width: 350, height: 771)

        let crop = WindowDisplayCrop.locate(windowFrame: window, displayFrames: [laptop, leftMonitor])

        XCTAssertEqual(crop, WindowDisplayCrop(
            displayIndex: 1, sourceRect: CGRect(x: 560, y: 200, width: 350, height: 771)))
    }

    /// A clipped crop would no longer map one to one onto the window, and taps
    /// are placed from that mapping.
    func testAWindowAcrossTwoDisplaysGetsNoCrop() {
        let window = CGRect(x: -100, y: 100, width: 350, height: 771)

        XCTAssertNil(WindowDisplayCrop.locate(windowFrame: window, displayFrames: [laptop, leftMonitor]))
    }

    /// iPhone Mirroring parks its window far off screen at times (seen at x=18692).
    func testAWindowOffEveryDisplayGetsNoCrop() {
        let window = CGRect(x: 18692, y: 35, width: 420, height: 921)

        XCTAssertNil(WindowDisplayCrop.locate(windowFrame: window, displayFrames: [laptop]))
    }

    func testAnEmptyFrameGetsNoCrop() {
        XCTAssertNil(WindowDisplayCrop.locate(windowFrame: .zero, displayFrames: [laptop]))
    }
}

final class CaptureHealthLineTests: XCTestCase {

    private let grantee = HostApp.Grantee.app(name: "iTerm")

    func testACaptureReportsItsLatency() {
        XCTAssertEqual(
            CaptureHealthLine.line(captureMs: 200, captured: true, miss: nil,
                                   screenRecordingGranted: true, grantee: grantee),
            "[ok] Screen capture working (200 ms)")
    }

    /// The report in mirroir-mcp#99: the grant is on, and the line blamed it anyway.
    func testWithTheGrantInPlaceTheLineNamesWhatFailedNotThePermission() {
        let line = CaptureHealthLine.line(
            captureMs: 900, captured: false, miss: .targetNotInFront(.captureError),
            screenRecordingGranted: true, grantee: grantee)

        XCTAssertTrue(line.hasPrefix(
            "[FAIL] Screen capture returned no image although Screen Recording is granted: "), line)
        XCTAssertTrue(line.contains("ScreenCaptureKit returned no image (error)"), line)
        XCTAssertTrue(line.contains("Bring iPhone Mirroring to the front"), line)
        XCTAssertFalse(line.contains(PermissionGuidance.hint(.screenRecording, grantee: grantee)), line)
    }

    /// Measured on macOS 27.2.1 with the display asleep: ScreenCaptureKit lists
    /// no display and fails with -3811, and the line used to say "bring iPhone
    /// Mirroring to the front".
    func testASleepingDisplayIsNamedWhateverTheGrantSays() {
        for granted in [true, false, nil] as [Bool?] {
            let line = CaptureHealthLine.line(
                captureMs: 900, captured: false, miss: .displayAsleep(.captureError),
                screenRecordingGranted: granted, grantee: grantee)

            XCTAssertTrue(line.hasPrefix("[FAIL] Screen capture returned no image: "), line)
            XCTAssertTrue(line.contains("the Mac's display is asleep"), line)
            XCTAssertTrue(line.hasSuffix(CaptureHealthLine.wakeTheDisplay + ", then run check_health again."), line)
            XCTAssertFalse(line.contains("Bring iPhone Mirroring to the front"), line)
        }
    }

    func testAReadFailureWhileTheDisplaySleepsAsksToWakeIt() {
        let message = ScreenReadFailure.message(
            "Could not read the screen.", targetName: "iPhone Mirroring", state: .paused,
            capture: CaptureDiagnosis(screenRecordingGranted: true, miss: .displayAsleep(.captureError),
                                      grantee: grantee))

        XCTAssertTrue(message.contains("the Mac's display is asleep"), message)
        XCTAssertTrue(message.contains("The user must wake the Mac's display"), message)
        XCTAssertTrue(message.hasSuffix(AgentInstruction.waitForUser), message)
    }

    func testDoctorAsksToWakeTheDisplayNotARestart() {
        let check = DoctorCaptureCheck.verdict(nil, windowSize: nil, grantee: grantee,
                                               miss: .displayAsleep(.timedOut))

        XCTAssertEqual(check.fixHint, CaptureHealthLine.wakeTheDisplay + ", then run doctor again.")
        XCTAssertTrue(check.detail.contains("(timeout)"), check.detail)
    }

    func testAFailedFallbackWithTheGrantInPlaceSuggestsTheRestart() {
        let line = CaptureHealthLine.line(
            captureMs: 900, captured: false, miss: .screencaptureFailed(.windowNotShareable),
            screenRecordingGranted: true, grantee: grantee)

        XCTAssertTrue(line.contains("(not_shareable)"), line)
        XCTAssertTrue(line.hasSuffix(PermissionGuidance.restart(grantee) + "."), line)
    }

    func testWithoutTheGrantTheLineStillPointsAtThePermission() {
        let expected = "[FAIL] Screen capture failed — "
            + PermissionGuidance.hint(.screenRecording, grantee: grantee)

        for granted in [false, nil] as [Bool?] {
            XCTAssertEqual(
                CaptureHealthLine.line(captureMs: 0, captured: false, miss: .targetNotInFront(.captureError),
                                       screenRecordingGranted: granted, grantee: grantee),
                expected)
        }
        XCTAssertEqual(
            CaptureHealthLine.line(captureMs: 0, captured: false, miss: nil,
                                   screenRecordingGranted: true, grantee: grantee),
            expected, "with no recorded reason there is nothing better to say")
    }
}

final class InputGrantWarningTests: XCTestCase {

    private func check(_ name: String, _ status: CheckStatus) -> DoctorCheck {
        DoctorCheck(name: name, status: status, detail: status == .passed ? "permitted" : "not permitted",
                    fixHint: status == .passed ? nil : "turn it on")
    }

    func testEveryGrantInPlaceAddsNoWarning() {
        XCTAssertNil(InputGrantCheck.warning([check("Accessibility", .passed), check("Event posting", .passed)]))
    }

    /// macOS drops the events without an error, so the reply must say it.
    func testAMissingGrantIsNamedWithItsFix() {
        let warning = InputGrantCheck.warning([check("Accessibility", .passed), check("Event posting", .failed)])
        XCTAssertEqual(warning, "Warning: input may not have reached the phone. "
            + "Event posting: not permitted — turn it on " + AgentInstruction.waitForUser)
    }

    /// After every input tool: with both grants held it must not name the
    /// holding app, which walks the process tree and reads a bundle.
    func testHeldGrantsReportNothingWithoutNamingTheHolder() {
        var named = 0
        let lacking = InputGrantCheck.missing(trusted: { true }, preflight: { true },
                                              grantee: { named += 1; return nil })
        XCTAssertTrue(lacking.isEmpty)
        XCTAssertEqual(named, 0)
    }

    func testEachMissingGrantIsReportedWithTheHolderInItsFix() {
        let holder = HostApp.Grantee.app(name: "iTerm")
        var named = 0
        let lacking = InputGrantCheck.missing(trusted: { false }, preflight: { false },
                                              grantee: { named += 1; return holder })
        let expected = [DoctorCommand.checkAccessibility(grantee: holder, trusted: false),
                        InputGrantCheck.run(grantee: holder, preflight: { false })]
        XCTAssertEqual(lacking.map(\.name), expected.map(\.name))
        XCTAssertEqual(lacking.map(\.fixHint), expected.map(\.fixHint))
        XCTAssertEqual(lacking.map(\.status), [.failed, .failed])
        XCTAssertTrue(lacking.allSatisfy { $0.fixHint?.contains("iTerm") == true })
        XCTAssertEqual(named, 1)
        XCTAssertEqual(InputGrantCheck.missing(trusted: { true }, preflight: { false }, grantee: { holder }).map(\.name),
                       [InputGrantCheck.name])
    }

    /// The server adds the warning to a tool that sends input, never to a read.
    func testTheServerWarnsAfterAnInputToolOnly() {
        let posts = Counter()
        let server = MCPServer(policy: PermissionPolicy(skipPermissions: true, config: nil), transport: .stdio)
        for name in ["tap", "screenshot"] {
            server.registerTool(MCPToolDefinition(
                name: name, description: name, inputSchema: [:],
                handler: { _ in posts.add(); return .text("ok") }))
        }
        let failed = check(InputGrantCheck.name, .failed)
        server.setInputGrants({ [failed] }, hidPosts: { posts.value })

        XCTAssertEqual(texts(server, "tap"), ["ok", InputGrantCheck.warning([failed])!])
        XCTAssertEqual(texts(server, "screenshot"), ["ok"])
    }

    /// GitHub #116: on macOS 27.3 keys sent to the window arrived, and the reply still said they may not have.
    func testNoEventPostingWarningWhenTheCallPostedNothingToTheHIDTap() {
        let server = MCPServer(policy: PermissionPolicy(skipPermissions: true, config: nil), transport: .stdio)
        server.registerTool(MCPToolDefinition(
            name: "press_key", description: "", inputSchema: [:], handler: { _ in .text("ok") }))
        let posting = check(InputGrantCheck.name, .failed)
        server.setInputGrants({ [posting] }, hidPosts: { 7 })
        XCTAssertEqual(texts(server, "press_key"), ["ok"])

        // Accessibility is needed on every path.
        let accessibility = check("Accessibility", .failed)
        server.setInputGrants({ [accessibility, posting] }, hidPosts: { 7 })
        XCTAssertEqual(texts(server, "press_key"), ["ok", InputGrantCheck.warning([accessibility])!])
    }

    /// While permissions.json does not read, every input reply says which rules apply.
    func testInputRepliesCarryTheUnreadablePermissionsFile() {
        let policy = PermissionPolicy(
            skipPermissions: true, config: nil,
            fileSource: { PermissionReading(config: nil, problem: "p.json cannot be read: x") })
        let server = MCPServer(policy: policy, transport: .stdio)
        for name in ["tap", "screenshot"] {
            server.registerTool(MCPToolDefinition(
                name: name, description: name, inputSchema: [:], handler: { _ in .text("ok") }))
        }
        XCTAssertEqual(texts(server, "tap"), ["ok", policy.fileWarning!])
        XCTAssertEqual(texts(server, "screenshot"), ["ok"])
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    private func texts(_ server: MCPServer, _ tool: String) -> [String] {
        let response = server.handleRequest(JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string(tool), "arguments": .object([:])])))
        guard case .object(let result) = response?.result, case .array(let content) = result["content"] else {
            return []
        }
        return content.compactMap {
            guard case .object(let item) = $0, case .string(let text) = item["text"] else { return nil }
            return text
        }
    }
}
