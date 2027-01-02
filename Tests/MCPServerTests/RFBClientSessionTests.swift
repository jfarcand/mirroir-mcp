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
// ABOUTME: Tests for one viewer client session over an in-memory transport: handshake, password brake, tile diff, input, status.
// ABOUTME: The hub's frame stream is fed by hand and its tool calls are recorded, so every byte and call is checked.

import CoreGraphics
import XCTest
import HelperLib
@testable import mirroir_mcp

final class RFBClientSessionTests: XCTestCase {

    private var stream: FedFrameStream!
    private var caller: RecordingToolCaller!
    private var hub: ViewerHub!

    override func setUp() {
        super.setUp()
        stream = FedFrameStream()
        caller = RecordingToolCaller()
        hub = ViewerFixtures.hub(stream: stream, caller: caller)
    }

    private func vncSession(throttle: AuthThrottle = AuthThrottle(baseDelay: 0.01, maxDelay: 0.02),
                            transport: InMemoryTransport = InMemoryTransport()) throws -> RFBClientSession {
        let session = try RFBClientSession(hub: hub, transport: transport, auth: .vncPassword(ViewerFixtures.password),
                                           kind: "vnc", throttle: throttle, principal: .owner)
        session.start()
        XCTAssertTrue(transport.waitStarted())
        return session
    }

    private func encodings(_ list: [Int32]) -> [UInt8] {
        RFBClientMessage.setEncodings(list).serialized()
    }

    private func request(incremental: Bool, width: Int = 64, height: Int = 128) -> [UInt8] {
        RFBClientMessage.framebufferUpdateRequest(
            incremental: incremental, rect: RFBRect(x: 0, y: 0, width: width, height: height)).serialized()
    }

    // MARK: - Handshake

    func testServerInitWaitsForTheFirstFrameAndCarriesItsSize() throws {
        let transport = InMemoryTransport()
        _ = try vncSession(transport: transport)
        let client = RFBTranscript(transport: transport)
        let publisher = DispatchQueue(label: "test.publish")
        publisher.asyncAfter(deadline: .now() + 0.3) { [stream] in
            _ = waitUntil { stream?.subscriberCount == 1 }
            if let frame = try? ViewerFixtures.frame(width: 80, height: 160, sequence: 1) { stream?.publish(frame) }
        }
        let initMessage = try client.handshakeVNC(password: ViewerFixtures.password)
        XCTAssertEqual(initMessage.width, 80)
        XCTAssertEqual(initMessage.height, 160)
        XCTAssertEqual(initMessage.name, ViewerHub.baseName)
    }

    func testTheStreamStartsOnlyAfterTheRightPassword() throws {
        let transport = InMemoryTransport()
        _ = try vncSession(transport: transport)
        XCTAssertEqual(try transport.read(12), Array("RFB 003.008\n".utf8))
        transport.deliver(Array("RFB 003.008\n".utf8))
        _ = try transport.read(2)
        transport.deliver([2])
        _ = try transport.read(16)
        XCTAssertEqual(stream.subscriberCount, 0, "nothing is captured for an unauthenticated client")
    }

    func testAWrongPasswordIsRefusedAfterADelayAndCloses() throws {
        let transport = InMemoryTransport()
        _ = try vncSession(transport: transport)
        let client = RFBTranscript(transport: transport)
        _ = try transport.read(12)
        transport.deliver(Array("RFB 003.008\n".utf8))
        _ = try transport.read(2)
        transport.deliver([2])
        let challenge = try transport.read(16)
        transport.deliver(try RFBVNCAuth.response(challenge: challenge, password: "wrongpwd"))
        XCTAssertEqual(try client.u32(), 1, "SecurityResult failed")
        let reason = String(decoding: try transport.read(try client.u32()), as: UTF8.self)
        XCTAssertEqual(reason, "authentication failed")
        XCTAssertTrue(waitUntil { transport.isClosed })
        XCTAssertEqual(stream.subscriberCount, 0)
    }

    func testRepeatedWrongPasswordsLockThePortOut() throws {
        let throttle = AuthThrottle(baseDelay: 0.001, maxDelay: 0.002, lockoutThreshold: 2, lockoutSeconds: 60)
        for _ in 0..<2 {
            let transport = InMemoryTransport()
            _ = try vncSession(throttle: throttle, transport: transport)
            _ = try transport.read(12)
            transport.deliver(Array("RFB 003.008\n".utf8))
            _ = try transport.read(2)
            transport.deliver([2])
            let challenge = try transport.read(16)
            transport.deliver(try RFBVNCAuth.response(challenge: challenge, password: "nopenope"))
            XCTAssertTrue(waitUntil { transport.isClosed })
        }
        // Locked: even the right password gets no challenge.
        let transport = InMemoryTransport()
        _ = try vncSession(throttle: throttle, transport: transport)
        let client = RFBTranscript(transport: transport)
        _ = try transport.read(12)
        transport.deliver(Array("RFB 003.008\n".utf8))
        XCTAssertEqual(try client.u8(), 0, "no security types: the connection failed")
        let reason = String(decoding: try transport.read(try client.u32()), as: UTF8.self)
        XCTAssertTrue(reason.contains("too many wrong passwords"), reason)
        XCTAssertTrue(waitUntil { transport.isClosed })
    }

    // MARK: - Updates

    private func connectedClient(encodings list: [Int32] = [RFBEncoding.raw]) throws
        -> (InMemoryTransport, RFBTranscript, WindowFrame) {
        let transport = InMemoryTransport()
        _ = try vncSession(transport: transport)
        let client = RFBTranscript(transport: transport)
        let frame = try ViewerFixtures.frame(sequence: 1)
        DispatchQueue.global().async { [stream] in
            _ = waitUntil { stream?.subscriberCount == 1 }
            stream?.publish(frame)
        }
        _ = try client.handshakeVNC(password: ViewerFixtures.password)
        transport.deliver(encodings(list))
        return (transport, client, frame)
    }

    func testAnIncrementalRequestGetsOnlyTheTileThatChanged() throws {
        let (transport, client, first) = try connectedClient()
        transport.deliver(request(incremental: false))
        let full = try client.update()
        XCTAssertEqual(full.map(\.rect), [RFBRect(x: 0, y: 0, width: 64, height: 128)])

        // ScreenCaptureKit marks the whole frame dirty; only one pixel differs.
        transport.deliver(request(incremental: true))
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(transport.unread.isEmpty, "a still screen keeps the request open")
        stream.publish(try ViewerFixtures.frame(changing: first, x: 10, y: 70, sequence: 2))
        let partial = try client.update()
        XCTAssertEqual(partial.map(\.rect), [RFBRect(x: 0, y: 64, width: 64, height: 64)])
        XCTAssertEqual(partial.first?.encoding, RFBEncoding.raw)
    }

    func testNoUpdateIsSentWithoutARequest() throws {
        let (transport, _, first) = try connectedClient()
        stream.publish(try ViewerFixtures.frame(changing: first, x: 1, y: 1, sequence: 2))
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertTrue(transport.unread.isEmpty)
    }

    func testAClientThatCannotResizeIsClosedWhenTheWindowTurns() throws {
        let (transport, client, _) = try connectedClient()
        transport.deliver(request(incremental: false))
        _ = try client.update()
        transport.deliver(request(incremental: true))
        stream.publish(try ViewerFixtures.frame(width: 128, height: 64, sequence: 2))
        XCTAssertTrue(waitUntil { transport.isClosed })
    }

    func testAResizeIsAnnouncedToAClientThatFollowsIt() throws {
        let (transport, client, _) = try connectedClient(encodings: [RFBEncoding.raw, RFBEncoding.desktopSize])
        transport.deliver(request(incremental: false))
        _ = try client.update()
        transport.deliver(request(incremental: true))
        stream.publish(try ViewerFixtures.frame(width: 128, height: 64, sequence: 2))
        let rects = try client.update()
        XCTAssertEqual(rects.first?.encoding, RFBEncoding.desktopSize)
        XCTAssertEqual(rects.first?.rect, RFBRect(x: 0, y: 0, width: 128, height: 64))
        XCTAssertEqual(rects.dropFirst().map(\.rect), [RFBRect(x: 0, y: 0, width: 128, height: 64)])
    }

    // MARK: - Input and status

    func testAClickBecomesATapAtTheMappedWindowPoint() throws {
        let (transport, client, _) = try connectedClient()
        transport.deliver(request(incremental: false))
        _ = try client.update()
        transport.deliver(RFBClientMessage.pointerEvent(buttonMask: 1, x: 20, y: 40).serialized())
        transport.deliver(RFBClientMessage.pointerEvent(buttonMask: 0, x: 20, y: 40).serialized())
        XCTAssertTrue(waitUntil { self.caller.calls.count == 1 })
        hub.input.waitUntilIdle()
        // The fixture's window is half the frame's pixel size: scale 2.
        XCTAssertEqual(caller.calls.first, RecordingToolCaller.Call(
            tool: "tap", arguments: ["x": .number(10), "y": .number(20)], frameWindowSize: CGSize(width: 32, height: 64)))
    }

    func testKeysAndCommandDigitsBecomeTheirTools() throws {
        let (transport, _, _) = try connectedClient()
        for keysym: UInt32 in [0x68, 0x69] {
            transport.deliver(RFBClientMessage.keyEvent(down: true, keysym: keysym).serialized())
            transport.deliver(RFBClientMessage.keyEvent(down: false, keysym: keysym).serialized())
        }
        transport.deliver(RFBClientMessage.keyEvent(down: true, keysym: 0xFFEB).serialized())
        transport.deliver(RFBClientMessage.keyEvent(down: true, keysym: 0x31).serialized())
        let home = RecordingToolCaller.Call(
            tool: "press_key",
            arguments: ["key": .string(MirroringShortcutKeys.home), "modifiers": .array([.string("command")])],
            frameWindowSize: nil)
        XCTAssertTrue(waitUntil { self.caller.calls.contains(home) }, "Super+1 is Home, sent as iPhone Mirroring's Cmd+1")
        let typed = caller.calls.filter { $0.tool == "type_text" }.compactMap { $0.arguments["text"]?.asString() }
        XCTAssertEqual(typed.joined(), "hi")
    }

    func testTheBrowserClientSeesAgentDrivingAndThePausedMirror() throws {
        let bridge = LockedWindowBridge()
        hub = ViewerFixtures.hub(stream: stream, caller: caller, bridge: bridge)
        let transport = InMemoryTransport()
        let session = try RFBClientSession(hub: hub, transport: transport, auth: .preAuthenticatedToken,
                                           kind: "web", throttle: nil, principal: .owner)
        session.start()
        XCTAssertTrue(transport.waitStarted())
        let client = RFBTranscript(transport: transport)
        stream.publish(try ViewerFixtures.frame(sequence: 1))
        _ = try client.handshakeToken()
        transport.deliver(encodings([RFBEncoding.raw, RFBEncoding.desktopName, RFBEncoding.mirroirStatus]))
        transport.deliver(request(incremental: false))
        let first = try client.update()
        XCTAssertTrue(first.contains { $0.encoding == RFBEncoding.mirroirStatus })

        let driving = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { [hub] in
            hub?.duringAgentCall {
                driving.signal()
                release.wait()
            }
        }
        driving.wait()
        let rects = try client.update()
        release.signal()
        let name = rects.first { $0.encoding == RFBEncoding.desktopName }.map { String(decoding: $0.payload, as: UTF8.self) }
        XCTAssertEqual(name, "iPhone — agent driving")
        let status = try XCTUnwrap(rects.first { $0.encoding == RFBEncoding.mirroirStatus })
        XCTAssertTrue(try JSONDecoder().decode(RFBMirroirStatus.self, from: Data(status.payload)).agentDriving)
        XCTAssertEqual(ViewerHub.desktopName(for: RFBMirroirStatus(
            agentDriving: false, hostFocusBorrowed: false, dragMode: .handback, paused: true, inputRefusal: nil)),
            "iPhone — paused")
    }

    /// The status already says the mirror is paused; its refusal is not shown a second time.
    func testAPausedRefusalIsNotRepeatedAsAnInputRefusal() {
        caller.refusals["press_key"] = ViewerToolResult.pausedByMirroring.text
        hub.input.enqueue([.pressKey(key: "a", modifiers: [])], frameWindowSize: nil)
        hub.input.waitUntilIdle()
        XCTAssertNil(hub.status.inputRefusal)

        caller.refusals["press_key"] = "press_key is not allowed"
        hub.input.enqueue([.pressKey(key: "a", modifiers: [])], frameWindowSize: nil)
        hub.input.waitUntilIdle()
        XCTAssertEqual(hub.status.inputRefusal, "press_key is not allowed")
    }

    /// A refusal about the pause ("the Mac's screen is locked") goes once the phone is back.
    func testAPauseRefusalClearsWhenTheMirrorReconnects() throws {
        let bridge = LockedWindowBridge()
        hub = ViewerFixtures.hub(stream: stream, caller: caller, bridge: bridge)
        let transport = InMemoryTransport()
        let session = try RFBClientSession(hub: hub, transport: transport, auth: .preAuthenticatedToken,
                                           kind: "web", throttle: nil, principal: .owner)
        session.start()
        XCTAssertTrue(transport.waitStarted())
        let client = RFBTranscript(transport: transport)
        stream.publish(try ViewerFixtures.frame(sequence: 1))
        _ = try client.handshakeToken()

        bridge.setState(.paused)
        XCTAssertTrue(waitUntil { self.hub.status.paused })
        caller.refusals["resume"] = "iPhone Mirroring is paused, and Resume does not clear it."
        hub.input.enqueue([.resume], frameWindowSize: nil)
        hub.input.waitUntilIdle()
        XCTAssertNotNil(hub.status.inputRefusal)

        bridge.setState(.connected)
        XCTAssertTrue(waitUntil { !self.hub.status.paused })
        XCTAssertNil(hub.status.inputRefusal)
    }

    func testTheBrowserClientGetsEveryH264FrameStartingWithAResetKeyframe() throws {
        hub = ViewerHub(stream: stream, bridge: LockedWindowBridge(), caller: caller, dragMode: .handback,
                        pasteboard: MemoryPasteboard(), pollInterval: .milliseconds(50),
                        makeEncoder: { ScriptedVideoEncoder(output: $0) })
        let transport = InMemoryTransport()
        let session = try RFBClientSession(hub: hub, transport: transport, auth: .preAuthenticatedToken,
                                           kind: "web", throttle: nil, principal: .owner)
        session.start()
        XCTAssertTrue(transport.waitStarted())
        let client = RFBTranscript(transport: transport)
        stream.publish(try ViewerFixtures.frame(sequence: 1))
        _ = try client.handshakeToken()
        // One read, as the page sends them: joining asks a keyframe, and the
        // full refresh right behind it must not ask a second.
        transport.deliver(encodings([RFBEncoding.openH264, RFBEncoding.raw, RFBEncoding.mirroirStatus])
                          + request(incremental: false))
        let first = try client.update()
        let video = try XCTUnwrap(first.first { $0.encoding == RFBEncoding.openH264 })
        XCTAssertEqual(Array(video.payload[4..<8]), [0, 0, 0, 1], "a joining client resets its decoder")
        XCTAssertEqual(video.payload.last, 0x67, "and starts on a keyframe")

        // No new request: the page keeps one open, so the next frame follows.
        stream.publish(try ViewerFixtures.frame(sequence: 2, shade: 0x90))
        let next = try client.update()
        let predicted = try XCTUnwrap(next.first { $0.encoding == RFBEncoding.openH264 })
        XCTAssertEqual(Array(predicted.payload[4..<8]), [0, 0, 0, 0])
        XCTAssertEqual(predicted.payload.last, 0x41)
    }

    func testABackedUpVideoClientSkipsFramesThenAsksForOneKeyframe() throws {
        let encoders = EncoderBox()
        hub = ViewerHub(stream: stream, bridge: LockedWindowBridge(), caller: caller, dragMode: .handback,
                        pasteboard: MemoryPasteboard(), pollInterval: .milliseconds(50),
                        makeEncoder: { encoders.make($0) })
        let transport = InMemoryTransport()
        let session = try RFBClientSession(hub: hub, transport: transport, auth: .preAuthenticatedToken,
                                           kind: "web", throttle: nil, principal: .owner,
                                           maxBacklogBytes: 64)
        session.start()
        XCTAssertTrue(transport.waitStarted())
        let client = RFBTranscript(transport: transport)
        stream.publish(try ViewerFixtures.frame(sequence: 1))
        _ = try client.handshakeToken()
        transport.holdsCompletions = true
        transport.deliver(encodings([RFBEncoding.openH264, RFBEncoding.raw, RFBEncoding.mirroirStatus]))
        _ = try client.update()
        let encoder = try XCTUnwrap(encoders.made)
        let asked = encoder.keyframeRequests

        for sequence: UInt64 in 2...4 { stream.publish(try ViewerFixtures.frame(sequence: sequence)) }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertTrue(transport.unread.isEmpty, "a client behind on its socket gets no frames")
        XCTAssertEqual(encoder.keyframeRequests, asked, "and asks for nothing while behind")

        transport.releaseCompletions()
        for sequence: UInt64 in 5...7 { stream.publish(try ViewerFixtures.frame(sequence: sequence)) }
        let resumed = try client.update()
        let video = try XCTUnwrap(resumed.first { $0.encoding == RFBEncoding.openH264 })
        XCTAssertEqual(video.payload.last, 0x67, "it resumes on a keyframe")
        XCTAssertEqual(encoder.keyframeRequests, asked + 1, "asked for once")
    }

    func testThePausedMirrorIsInTheStatusAndTheName() throws {
        let bridge = StubBridge()
        bridge.state = .paused
        hub = ViewerFixtures.hub(stream: stream, caller: caller, bridge: bridge)
        _ = try connectedClient()
        XCTAssertTrue(waitUntil { self.hub.status.paused })
        XCTAssertEqual(hub.desktopName, "iPhone — paused")
    }

    func testPhoneClipboardReachesClientsAndClientTextReachesThePasteboard() throws {
        let pasteboard = MemoryPasteboard()
        hub = ViewerFixtures.hub(stream: stream, caller: caller, pasteboard: pasteboard)
        let (transport, client, _) = try connectedClient()
        pasteboard.receiveFromPhone("from the phone")
        XCTAssertEqual(try client.u8(), RFBServerMessageType.serverCutText.rawValue)
        _ = try transport.read(3)
        XCTAssertEqual(String(decoding: try transport.read(try client.u32()), as: UTF8.self), "from the phone")

        transport.deliver(RFBClientMessage.clientCutText("from the viewer").serialized())
        XCTAssertTrue(waitUntil { pasteboard.string() == "from the viewer" })
    }

    func testTheClipboardFollowsThePermissionPolicy() throws {
        caller.forbidden = [ViewerHub.copyTool, ViewerInputBridge.pasteTool]
        let pasteboard = MemoryPasteboard()
        hub = ViewerFixtures.hub(stream: stream, caller: caller, pasteboard: pasteboard)
        let (transport, client, _) = try connectedClient()
        pasteboard.receiveFromPhone("from the phone")
        // Several polls (50 ms each) pass; the copied text is never sent, so
        // the first message the client reads is the frame it asks for.
        usleep(300_000)
        transport.deliver(request(incremental: false))
        XCTAssertFalse(try client.update().isEmpty)

        transport.deliver(RFBClientMessage.clientCutText("from the viewer").serialized())
        XCTAssertTrue(waitUntil { self.hub.status.inputRefusal != nil })
        XCTAssertEqual(pasteboard.string(), "from the phone", "the viewer's text never reached the pasteboard")
    }

    func testLeavingWithATouchHeldReleasesIt() throws {
        let (transport, client, _) = try connectedClient()
        transport.deliver(request(incremental: false))
        _ = try client.update()
        transport.deliver(RFBClientMessage.pointerEvent(buttonMask: 1, x: 10, y: 10).serialized())
        transport.deliver(RFBClientMessage.pointerEvent(buttonMask: 1, x: 10, y: 60).serialized())
        XCTAssertTrue(waitUntil { self.caller.calls.contains { $0.tool == "touch" } })
        transport.close(.normal)
        XCTAssertTrue(waitUntil {
            self.caller.calls.last.map { $0.tool == "touch" && $0.arguments["action"] == .string("cancel") } ?? false
        })
        XCTAssertEqual(stream.subscriberCount, 0, "the last client leaving stops the stream")
    }
}

/// Keeps the encoder a hub made, so a test can read what it was asked.
final class EncoderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var encoder: ScriptedVideoEncoder?

    func make(_ output: @escaping @Sendable (Result<EncodedVideoFrame, VideoEncodingError>) -> Void)
        -> any VideoFrameEncoding {
        let made = ScriptedVideoEncoder(output: output)
        lock.withLock { encoder = made }
        return made
    }

    var made: ScriptedVideoEncoder? { lock.withLock { encoder } }
}
