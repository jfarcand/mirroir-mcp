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
// ABOUTME: What one client switches to, explores, compiles or records is not changed, ended or shown by another.
// ABOUTME: Driven through the HTTP endpoint with two access tokens; the owner is the static serve token's holder.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class CallerSessionTests: TwoClientServerCase {

    private let serveToken = String(repeating: "t", count: ServeToken.minimumLength)
    private let desktopInput = StubInput()
    private let recorder = StubRecorder()

    override func makeRegistry(input: StubInput, describer: StubDescriber) -> TargetRegistry {
        func target(_ name: String, _ input: StubInput) -> TargetContext {
            TargetContext(name: name, targetType: "iphone-mirroring", bundleID: nil, bridge: StubBridge(),
                          input: input, capture: StubCapture(), describer: describer, recorder: recorder)
        }
        // As much text as an app's screen has, so a launch is read as done at once.
        let labels = ["Inbox", "Mailboxes", "Edit", "Updated Just Now", "Search"]
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: labels.enumerated().map { index, label in
                TapPoint(text: label, tapX: 50, tapY: Double(100 * (index + 1)), confidence: 0.99)
            },
            screenshotBase64: "")
        return TargetRegistry(
            targets: ["iphone": target("iphone", input), "ipad": target("ipad", desktopInput)],
            defaultName: "iphone")
    }

    /// A call of the owner: the same server, reached with the static serve token.
    private func ownerCall(_ tool: String, _ arguments: [String: JSONValue] = [:]) throws -> String {
        let oauth = try XCTUnwrap(config)
        defer { config = oauth }
        config = MCPHTTPEndpoint.Config(gate: AccessGate(credential: .serveToken(serveToken)), allowedOrigins: [])
        return try call(tool, arguments, bearer: serveToken)
    }

    private func activeLine(_ listing: String) -> String {
        listing.split(separator: "\n").first { $0.contains("(active)") }.map(String.init) ?? listing
    }

    // MARK: - switch_target

    func testASwitchMovesOnlyTheClientThatAskedForIt() throws {
        _ = try call("switch_target", ["target": .string("ipad")], bearer: alice)

        XCTAssertTrue(activeLine(try call("list_targets", [:], bearer: alice)).contains("ipad"))
        XCTAssertTrue(activeLine(try call("list_targets", [:], bearer: bob)).contains("iphone"))
        XCTAssertTrue(activeLine(try ownerCall("list_targets")).contains("iphone"))

        // The input itself: Bob's tap stays on the iPhone, Alice's goes where she switched.
        let tap: [String: JSONValue] = ["x": .number(10), "y": .number(20)]
        _ = try call("tap", tap, bearer: bob)
        XCTAssertEqual(input.tapCalls.count, 1)
        XCTAssertEqual(desktopInput.tapCalls.count, 0)
        _ = try call("tap", tap, bearer: alice)
        XCTAssertEqual(input.tapCalls.count, 1)
        XCTAssertEqual(desktopInput.tapCalls.count, 1)
    }

    func testTheOwnersSwitchMovesNoClient() throws {
        _ = try ownerCall("switch_target", ["target": .string("ipad")])
        XCTAssertTrue(activeLine(try ownerCall("list_targets")).contains("ipad"))
        XCTAssertTrue(activeLine(try call("list_targets", [:], bearer: bob)).contains("iphone"))
    }

    func testTheRouteOfACallReadsTheTargetOfItsCaller() throws {
        // The route is chosen before the handler runs: it must see the caller's target too.
        let seen = LockedNames()
        let registry = try XCTUnwrap(self.registry)
        server.setRemoteRoute { _, _ in
            seen.append(registry.activeTargetName)
            return nil
        }
        _ = try call("switch_target", ["target": .string("ipad")], bearer: alice)
        _ = try call("status", [:], bearer: alice)
        _ = try call("status", [:], bearer: bob)
        XCTAssertEqual(seen.names, ["iphone", "ipad", "iphone"])
    }

    func testTheViewerDrawsAndDrivesTheSameWindow() throws {
        let window = ActiveTargetWindowBridge(registry: registry)
        XCTAssertEqual(window.targetName, "iphone")
        _ = try call("switch_target", ["target": .string("ipad")], bearer: alice)
        XCTAssertEqual(window.targetName, "ipad", "the stream follows a client's switch")
        let driven = ToolCaller.$current.withValue(.viewer) { registry.activeTargetName }
        XCTAssertEqual(driven, window.targetName)
    }

    func testEveryCallerStartsOnTheRemoteTargetMadeTheDefault() throws {
        let remote = RemoteTarget(name: "xr", url: try XCTUnwrap(URL(string: "http://127.0.0.1:1/mcp")),
                                  credential: .token(env: "XR"))
        let registry = TargetRegistry(targets: ["iphone": try XCTUnwrap(self.registry.resolve("iphone"))],
                                      defaultName: "iphone", remotes: ["xr": remote], defaultRemote: "xr")
        XCTAssertEqual(registry.activeRemoteName, "xr")
        ToolCaller.$current.withValue(.grant("a")) {
            XCTAssertEqual(registry.activeRemoteName, "xr")
            XCTAssertTrue(registry.switchActive(to: "iphone"))
            XCTAssertNil(registry.activeRemoteName)
        }
        XCTAssertEqual(registry.activeRemoteName, "xr", "the owner did not switch")
    }

    // MARK: - Compiling and exploring

    func testAStepOneClientRecordsIsNotInAnothersCompilation() throws {
        let step: [String: JSONValue] = [
            "step_index": .number(0), "type": .string("type"), "label": .string("alice-secret"),
        ]
        let first = try call("record_step", step, bearer: alice)
        XCTAssertTrue(first.contains("Recorded step 0"), first)
        let save: [String: JSONValue] = ["skill_name": .string("no-such-skill")]
        let bobs = try call("save_compiled", save, bearer: bob)
        let alices = try call("save_compiled", save, bearer: alice)
        XCTAssertTrue(bobs.contains("No steps recorded"), bobs)
        XCTAssertFalse(alices.contains("No steps recorded"), alices)
    }

    func testAnExplorationIsItsClientsAlone() throws {
        let start: [String: JSONValue] = ["action": .string("start"), "app_name": .string("AliceApp")]
        let started = try call("generate_skill", start, bearer: alice)
        XCTAssertTrue(started.contains("Exploration started for 'AliceApp'"), started)

        let captured = try call("generate_skill", ["action": .string("capture")], bearer: bob)
        XCTAssertTrue(captured.contains("No active exploration session"), captured)
        let finished = try call("generate_skill", ["action": .string("finish")], bearer: bob)
        XCTAssertFalse(finished.contains("AliceApp"), finished)
        let bobs = try call("generate_skill", ["action": .string("start"), "app_name": .string("BobApp")], bearer: bob)
        XCTAssertFalse(bobs.contains("AliceApp"), bobs)

        let again = try call("generate_skill", start, bearer: alice)
        XCTAssertTrue(again.contains("already active for 'AliceApp'"), "hers is still running: \(again)")
    }

    func testTheClientAwayLongestGivesItsSessionUpFirstAndTheOwnerNever() {
        let sessions = PerCaller { CompilationSession() }
        let owners = sessions.value(for: .owner)
        let away = sessions.value(for: .grant("away"))
        let first = sessions.value(for: .grant("first"))
        for index in 0 ..< PerCaller<CompilationSession>.maxCallers - 2 {
            _ = sessions.value(for: .grant("other-\(index)"))
            XCTAssertTrue(first === sessions.value(for: .grant("first")), "a client that keeps calling keeps its own")
        }
        XCTAssertFalse(away === sessions.value(for: .grant("away")))
        XCTAssertTrue(owners === sessions.value(for: .owner))
    }

    // MARK: - Recording

    func testAnotherClientNeitherStopsARecordingNorLearnsItsFile() throws {
        recorder.stopResult = RecordingStop(filePath: "/tmp/alice.mov", error: nil)
        XCTAssertEqual(try call("start_recording", [:], bearer: alice), "Recording started")
        recorder.isRecording = true

        let stopped = try call("stop_recording", [:], bearer: bob)
        XCTAssertEqual(stopped, "You have no recording in progress")
        let started = try call("start_recording", [:], bearer: bob)
        XCTAssertTrue(started.contains("Another client is recording this screen"), started)
        XCTAssertFalse(started.contains("alice"), started)

        XCTAssertEqual(try call("stop_recording", [:], bearer: alice), "Recording saved to: /tmp/alice.mov")
        recorder.isRecording = false
        XCTAssertEqual(try call("start_recording", [:], bearer: bob), "Recording started")
    }

    func testARecordingThatEndedMakesRoomAndWaitsForItsClient() throws {
        XCTAssertEqual(try call("start_recording", [:], bearer: alice), "Recording started")
        recorder.stopResult = RecordingStop(filePath: "/tmp/alice.mov", error: nil, endedEarly: "it reached its limit")
        XCTAssertEqual(try call("start_recording", [:], bearer: bob), "Recording started")
        recorder.stopResult = RecordingStop(filePath: "/tmp/bob.mov", error: nil)

        let blocked = try call("start_recording", [:], bearer: alice)
        XCTAssertTrue(blocked.contains("Call stop_recording to collect it"), blocked)
        let alices = try call("stop_recording", [:], bearer: alice)
        XCTAssertTrue(alices.contains("/tmp/alice.mov") && alices.contains("it reached its limit"), alices)
        XCTAssertEqual(try call("stop_recording", [:], bearer: bob), "Recording saved to: /tmp/bob.mov")
    }

    func testTheOwnerStopsAClientsRecording() throws {
        recorder.stopResult = RecordingStop(filePath: "/tmp/alice.mov", error: nil)
        _ = try call("start_recording", [:], bearer: alice)
        recorder.isRecording = true
        XCTAssertEqual(try ownerCall("stop_recording"), "Recording saved to: /tmp/alice.mov")
    }

    func testAClientCannotStopTheOwnersRecording() throws {
        _ = try ownerCall("start_recording")
        recorder.isRecording = true
        XCTAssertEqual(try call("stop_recording", [:], bearer: bob), "You have no recording in progress")
        XCTAssertEqual(try ownerCall("stop_recording"), "Recording saved to: /tmp/test.mov")
    }

    func testTheOwnerCollectsARecordingItsClientLeftBehind() throws {
        _ = try call("start_recording", [:], bearer: alice)
        recorder.stopResult = RecordingStop(filePath: "/tmp/alice.mov", error: nil)
        _ = try call("start_recording", [:], bearer: bob)
        recorder.stopResult = RecordingStop(filePath: "/tmp/bob.mov", error: nil)
        XCTAssertEqual(try call("stop_recording", [:], bearer: bob), "Recording saved to: /tmp/bob.mov")
        XCTAssertEqual(try ownerCall("stop_recording"), "Recording saved to: /tmp/alice.mov")
    }

    func testTheOwnerIsToldWhichTargetIsBeingRecorded() throws {
        _ = try call("start_recording", ["target": .string("ipad")], bearer: alice)
        XCTAssertTrue(try ownerCall("stop_recording").contains("There is one on: ipad"))
        XCTAssertEqual(try ownerCall("stop_recording", ["target": .string("ipad")]),
                       "Recording saved to: /tmp/test.mov")
    }

    // MARK: - Window sizes and touches

    func testOneClientsReadDoesNotClearAnothersStaleCoordinates() {
        let target = "ledger-\(UUID().uuidString)"
        let before = CGSize(width: 424, height: 782), after = CGSize(width: 317, height: 699)
        ToolCaller.$current.withValue(.grant("a")) { WindowSizeLedger.record(target: target, size: before) }
        ToolCaller.$current.withValue(.grant("b")) {
            WindowSizeLedger.record(target: target, size: after)
            XCTAssertNil(WindowSizeLedger.refusal(target: target, current: after))
        }
        ToolCaller.$current.withValue(.grant("a")) {
            XCTAssertNotNil(WindowSizeLedger.refusal(target: target, current: after))
            WindowSizeLedger.forget(target: target)
        }
        ToolCaller.$current.withValue(.grant("b")) { WindowSizeLedger.forget(target: target) }
    }

    func testAHeldTouchIsItsClientsToMoveAndToLift() throws {
        let session = TouchSession(poster: RecordingTouchPoster())
        let bridge = StubBridge()
        let window = try XCTUnwrap(bridge.getWindowInfo())
        let input = InputSimulation(bridge: bridge, keyboardLayouts: .usQWERTY, touchSession: session)
        ToolCaller.$current.withValue(.grant("a")) {
            _ = session.begin(at: CGPoint(x: 11, y: 22), window: window, targetPID: nil, restorePoint: nil)
        }
        let refused = TouchSessionError.rejected(TouchSession.otherClientHolds)
        ToolCaller.$current.withValue(.grant("b")) {
            for command in [TouchCommand.begin(x: 1, y: 2), .move(x: 1, y: 2, durationMs: 10), .end, .cancel] {
                XCTAssertEqual(input.touch(command), .failure(refused))
            }
            XCTAssertEqual(session.heldRefusal(tool: "tap"), TouchSession.otherClientHolds)
        }
        XCTAssertTrue(session.isHeld)
        ToolCaller.$current.withValue(.grant("a")) {
            XCTAssertEqual(input.touch(.move(x: 30, y: 40, durationMs: 10)), .success(.moved(to: CGPoint(x: 30, y: 40))))
        }
        XCTAssertEqual(input.touch(.cancel), .success(.cancelled(releasedAt: CGPoint(x: 30, y: 40))),
                       "the owner may always release the Mac's button")
    }
}

/// The names a hook saw, in order.
private final class LockedNames: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    var names: [String] { lock.withLock { seen } }
    func append(_ name: String) { lock.withLock { seen.append(name) } }
}
