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
// ABOUTME: End-to-end tests of the live viewer against FakeMirroring: a raw TCP RFB client authenticates, reads frames and drives.
// ABOUTME: A recording input decorator checks the exact mapped window points; OCR checks that each input changed the screen.

import AppKit
import Darwin
import XCTest
import HelperLib
@testable import mirroir_mcp

final class ViewerIntegrationTests: XCTestCase {

    private static let password = "fakeview"
    /// How long a screen change may take to show in OCR.
    private static let screenTimeout: TimeInterval = 8
    /// Window points a mapped input may be off by: one frame pixel at 2x, rounded.
    private static let pointTolerance: CGFloat = 1

    private var bridge: MirroringBridge!
    private var describer: ScreenDescriber!
    private var recorder: TapRecordingInput!
    private var loop: SerialJobLoop!
    private var hub: ViewerHub!
    private var listener: RFBTCPListener!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try IntegrationTestHelper.ensureFakeMirroringRunning()
        bridge = MirroringBridge(bundleID: IntegrationTestHelper.fakeBundleID)
        guard IntegrationTestHelper.ensureWindowReady(bridge: bridge) else {
            throw IntegrationTestError.windowNotCapturable
        }
        let capture = ScreenCapture(bridge: bridge)
        describer = ScreenDescriber(bridge: bridge, capture: capture)
        recorder = TapRecordingInput(wrapping: InputSimulation(bridge: bridge))
        let context = TargetContext(name: "iphone", targetType: IPhoneMirroringTarget.configTypeName,
                                    bundleID: IntegrationTestHelper.fakeBundleID,
                                    profile: IPhoneMirroringTarget.profile, bridge: bridge, input: recorder,
                                    capture: capture, describer: describer, ocrDescriber: describer,
                                    recorder: ScreenRecorder(bridge: bridge),
                                    backtracker: OCRChevronBacktracker(), lifecycle: MirroringAppLifecycle())
        let registry = TargetRegistry(targets: ["iphone": context], defaultName: "iphone")
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .http)
        MirroirMCP.registerTools(server: server, registry: registry, policy: policy)
        loop = SerialJobLoop()
        let jobs = loop
        Thread { jobs?.runUntilClosed() }.start()
        hub = ViewerHub(stream: WindowFrameStream(bridge: bridge), bridge: bridge,
                        caller: ViewerLoopToolCaller(server: server, loop: loop, bridge: bridge), dragMode: .handback)
        listener = RFBTCPListener(port: 0, password: Self.password, hub: hub) { _ in }
        try listener.start()
    }

    override func tearDown() {
        listener?.stop()
        loop?.close()
        if let bridge {
            _ = bridge.triggerMenuAction(menu: "Scenario", item: "Settings")
            usleep(500_000)
            IntegrationTestHelper.ensureWindowReady(bridge: bridge)
        }
        super.tearDown()
    }

    /// Relaunch FakeMirroring on `scenario` and make its new window key: the
    /// first click on a window that is not key only focuses it.
    private func open(scenario: String) throws {
        XCTAssertTrue(bridge.triggerMenuAction(menu: "Scenario", item: scenario))
        usleep(500_000)
        guard IntegrationTestHelper.ensureWindowReady(bridge: bridge) else {
            throw IntegrationTestError.windowNotCapturable
        }
    }

    // MARK: - Client

    /// A connected, authenticated client and the framebuffer it was given.
    private func connect() throws -> (RawRFBClient, width: Int, height: Int) {
        let client = try RawRFBClient(port: try XCTUnwrap(listener.boundPort))
        XCTAssertEqual(try client.read(12), Array("RFB 003.008\n".utf8))
        client.send(Array("RFB 003.008\n".utf8))
        XCTAssertEqual(try client.read(2), [1, 2])
        client.send([2])
        let challenge = try client.read(16)
        client.send(try RFBVNCAuth.response(challenge: challenge, password: Self.password))
        XCTAssertEqual(try client.u32(), 0, "authenticated")
        client.send([1])
        let width = try client.u16()
        let height = try client.u16()
        _ = try client.read(RFBPixelFormat.wireLength)
        _ = try client.read(try client.u32())
        client.send(RFBClientMessage.setEncodings([RFBEncoding.raw]).serialized())
        return (client, width, height)
    }

    /// Frame pixels per window point, from the framebuffer the client was given.
    private func scale(width: Int) throws -> CGFloat {
        let info = try XCTUnwrap(bridge.getWindowInfo())
        return CGFloat(width) / info.size.width
    }

    private func pixel(_ point: CGPoint, scale: CGFloat) -> (Int, Int) {
        (Int((point.x * scale).rounded()), Int((point.y * scale).rounded()))
    }

    private func element(_ text: String) throws -> TapPoint {
        let screen = try XCTUnwrap(describer.describe(), "describe failed")
        return try XCTUnwrap(screen.elements.first { $0.text.caseInsensitiveCompare(text) == .orderedSame },
                             "'\(text)' not on screen: \(screen.elements.map(\.text))")
    }

    private func screenShows(_ accept: @escaping (String) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(Self.screenTimeout)
        while Date() < deadline {
            if let screen = describer.describe(), screen.elements.contains(where: { accept($0.text) }) { return true }
            usleep(300_000)
        }
        return false
    }

    private func waitFor(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(Self.screenTimeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(50_000)
        }
        return condition()
    }

    private func assertNear(_ actual: CGPoint?, _ expected: CGPoint, file: StaticString = #filePath, line: UInt = #line) {
        guard let actual else { return XCTFail("no point recorded", file: file, line: line) }
        XCTAssertEqual(actual.x, expected.x, accuracy: Self.pointTolerance, file: file, line: line)
        XCTAssertEqual(actual.y, expected.y, accuracy: Self.pointTolerance, file: file, line: line)
    }

    // MARK: - Tests

    func testFramesArriveAtTheWindowsPixelSizeAndAreNotBlank() throws {
        let (client, width, height) = try connect()
        let info = try XCTUnwrap(bridge.getWindowInfo())
        let scale = CGFloat(width) / info.size.width
        XCTAssertTrue(scale >= 1 && scale <= 3, "scale \(scale)")
        XCTAssertEqual(CGFloat(height), info.size.height * scale, accuracy: 2)
        client.send(RFBClientMessage.framebufferUpdateRequest(
            incremental: false, rect: RFBRect(x: 0, y: 0, width: width, height: height)).serialized())
        let rects = try client.rawUpdate()
        XCTAssertEqual(rects.map(\.rect), [RFBRect(x: 0, y: 0, width: width, height: height)])
        let colours = Set(stride(from: 0, to: rects[0].pixels.count, by: 4 * 997).map { rects[0].pixels[$0] })
        XCTAssertGreaterThan(colours.count, 3, "a blank frame")
    }

    func testAClickOnGeneralTapsItsPointAndOpensIt() throws {
        try open(scenario: "Settings")
        let general = try element("General")
        let (client, width, _) = try connect()
        let scale = try scale(width: width)
        let (x, y) = pixel(CGPoint(x: general.tapX, y: general.tapY), scale: scale)
        client.send(RFBClientMessage.pointerEvent(buttonMask: 1, x: x, y: y).serialized())
        client.send(RFBClientMessage.pointerEvent(buttonMask: 0, x: x, y: y).serialized())
        XCTAssertTrue(waitFor { !self.recorder.recordedTaps.isEmpty }, "no tap reached the input")
        assertNear(recorder.recordedTaps.first, CGPoint(x: general.tapX, y: general.tapY))
        // On a freshly relaunched FakeMirroring the first HID click only
        // focuses the window (measured 2026-11-30: the second one opens
        // General); TapNavigationTests allows the same second attempt.
        if !screenShows({ $0 == "Keyboard" }) {
            client.send(RFBClientMessage.pointerEvent(buttonMask: 1, x: x, y: y).serialized())
            client.send(RFBClientMessage.pointerEvent(buttonMask: 0, x: x, y: y).serialized())
            XCTAssertTrue(screenShows { $0 == "Keyboard" }, "General did not open")
        }
        XCTAssertTrue(recorder.recordedTaps.allSatisfy {
            abs($0.x - general.tapX) <= Self.pointTolerance && abs($0.y - general.tapY) <= Self.pointTolerance
        }, "every click mapped to General: \(recorder.recordedTaps)")
    }

    func testTypingIntoTheLoginFieldShowsTheText() throws {
        try open(scenario: "Login")
        let username = try element("Username")
        let (client, width, _) = try connect()
        let (x, y) = pixel(CGPoint(x: username.tapX, y: username.tapY), scale: try scale(width: width))
        client.send(RFBClientMessage.pointerEvent(buttonMask: 1, x: x, y: y).serialized())
        client.send(RFBClientMessage.pointerEvent(buttonMask: 0, x: x, y: y).serialized())
        XCTAssertTrue(waitFor { !self.recorder.recordedTaps.isEmpty })
        for character in "hello".unicodeScalars {
            client.send(RFBClientMessage.keyEvent(down: true, keysym: character.value).serialized())
            client.send(RFBClientMessage.keyEvent(down: false, keysym: character.value).serialized())
        }
        XCTAssertTrue(waitFor { self.recorder.recordedTypes.joined() == "hello" }, "typed: \(recorder.recordedTypes)")
        XCTAssertTrue(screenShows { ScrollDeduplicator.levenshteinDistance($0.lowercased(), "hello") <= 1 },
                      "the typed text is not on screen")
    }

    func testTheWheelScrollsHealthFromThePointerPosition() throws {
        try open(scenario: "Health")
        let (client, width, height) = try connect()
        let scale = try scale(width: width)
        let center = (width / 2, height / 2)
        for _ in 0..<6 {
            client.send(RFBClientMessage.pointerEvent(buttonMask: 1 << 4, x: center.0, y: center.1).serialized())
            client.send(RFBClientMessage.pointerEvent(buttonMask: 0, x: center.0, y: center.1).serialized())
        }
        XCTAssertTrue(waitFor { !self.recorder.recordedSwipes.isEmpty })
        assertNear(recorder.recordedSwipes.first?.from,
                   CGPoint(x: CGFloat(center.0) / scale, y: CGFloat(center.1) / scale))
        hub.input.waitUntilIdle()
        let travel = recorder.recordedSwipes.reduce(0.0) { $0 + Double($1.from.y - $1.to.y) }
        XCTAssertEqual(travel, 6 * TimingConstants.viewerScrollStepPoints, accuracy: 1,
                       "six wheel clicks down move the finger up by six steps, each sent once")
        XCTAssertNil(hub.status.inputRefusal, "the swipe tool ran")
        // No OCR check here: on a 410x926 FakeMirroring window, made key
        // first, a direct InputSimulation.swipe of 40% of the window leaves
        // Health's "Steps" where it was too (measured 2026-11-30), so the
        // screen cannot show whether the viewer's swipe landed.
    }

    func testADragOnTheProfileSliderHoldsATouchAtTheMappedPoints() throws {
        try open(scenario: "Profile")
        let percent = try element("50%")
        let info = try XCTUnwrap(bridge.getWindowInfo())
        // The thumb sits at half of the 330-point track starting 40 points in.
        let start = CGPoint(x: 205 * info.size.width / 410, y: percent.tapY)
        let end = CGPoint(x: start.x + 120, y: start.y)
        let (client, width, _) = try connect()
        let scale = try scale(width: width)
        let from = pixel(start, scale: scale)
        let to = pixel(end, scale: scale)
        client.send(RFBClientMessage.pointerEvent(buttonMask: 1, x: from.0, y: from.1).serialized())
        for step in 1...6 {
            let x = from.0 + (to.0 - from.0) * step / 6
            client.send(RFBClientMessage.pointerEvent(buttonMask: 1, x: x, y: from.1).serialized())
            usleep(30_000)
        }
        client.send(RFBClientMessage.pointerEvent(buttonMask: 0, x: to.0, y: to.1).serialized())
        XCTAssertTrue(waitFor { self.recorder.recordedTouches.last == .end }, "touches: \(recorder.recordedTouches)")
        let touches = recorder.recordedTouches
        guard case .begin(let beganX, let beganY) = touches.first else { return XCTFail("no begin: \(touches)") }
        assertNear(CGPoint(x: beganX, y: beganY), start)
        guard case .move(let lastX, let lastY, _)? = touches.dropLast().last else { return XCTFail("no move: \(touches)") }
        assertNear(CGPoint(x: lastX, y: lastY), end)
        XCTAssertTrue(screenShows { $0.hasSuffix("%") && $0 != "50%" }, "the slider did not move")
    }
}

/// A blocking TCP client that speaks just enough RFB for these tests.
final class RawRFBClient {
    private let descriptor: Int32

    struct RawRect {
        let rect: RFBRect
        let pixels: [UInt8]
    }

    init(port: UInt16) throws {
        descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var timeout = timeval(tv_sec: 20, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw IntegrationTestError.windowInfoUnavailable }
    }

    deinit { close(descriptor) }

    func send(_ bytes: [UInt8]) {
        _ = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    }

    func read(_ count: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        var filled = 0
        while filled < count {
            let got = out.withUnsafeMutableBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return -1 }
                return Darwin.read(descriptor, base + filled, count - filled)
            }
            guard got > 0 else { throw IntegrationTestError.describeReturnedNil }
            filled += got
        }
        return out
    }

    func u16() throws -> Int {
        let bytes = try read(2)
        return Int(bytes[0]) << 8 | Int(bytes[1])
    }

    func u32() throws -> Int {
        let bytes = try read(4)
        return Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
    }

    /// One FramebufferUpdate of Raw rectangles at 32 bits per pixel.
    func rawUpdate() throws -> [RawRect] {
        XCTAssertEqual(try read(1), [0])
        _ = try read(1)
        let count = try u16()
        return try (0..<count).map { _ in
            let rect = RFBRect(x: try u16(), y: try u16(), width: try u16(), height: try u16())
            XCTAssertEqual(try u32(), Int(RFBEncoding.raw))
            return RawRect(rect: rect, pixels: try read(rect.width * rect.height * 4))
        }
    }
}
