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
// ABOUTME: Tests what a guest's viewer session may send, what it is shown, and how it ends, beside the owner's own viewer.
// ABOUTME: Real hub and sessions over an in-memory pipe; frames, encoder, pasteboard and tool calls are the viewer doubles.

import XCTest
import HelperLib
@testable import mirroir_mcp

/// Whether a share is still live, as a test decides it.
private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

final class GuestWatchSessionTests: XCTestCase {

    private var stream: FedFrameStream!
    private var caller: RecordingToolCaller!
    private var pasteboard: MemoryPasteboard!
    private var bridge: LockedWindowBridge!
    private var hub: ViewerHub!
    private var encoders: EncoderBox!
    private var showsIPhone: Switch!
    private let priya = GuestIdentity(share: ShareID(), admission: UUID())
    private let marc = GuestIdentity(share: ShareID(), admission: UUID())
    private let page = [RFBEncoding.openH264, RFBEncoding.hextile, RFBEncoding.raw, RFBEncoding.desktopName,
                        RFBEncoding.mirroirStatus]

    override func setUpWithError() throws {
        stream = FedFrameStream()
        caller = RecordingToolCaller()
        pasteboard = MemoryPasteboard()
        bridge = LockedWindowBridge()
        encoders = EncoderBox()
        showsIPhone = Switch()
        hub = makeHub()
        stream.publish(try ViewerFixtures.frame(sequence: 1))
    }

    private func makeHub(maxClients: Int = TimingConstants.viewerMaxClients) -> ViewerHub {
        ViewerHub(stream: stream, bridge: bridge, caller: caller, dragMode: .handback, pasteboard: pasteboard,
                  maySeeWindow: { [showsIPhone] _ in CallerScope.rules == nil || showsIPhone?.isOn == true },
                  maxClients: maxClients, pollInterval: .milliseconds(50),
                  makeEncoder: { [encoders] output in
                      encoders?.make(output) ?? ScriptedVideoEncoder(output: output)
                  })
    }

    private func watcher(_ guest: GuestIdentity, live: Switch = Switch(),
                         budget: GuestRequestBudget = GuestRequestBudget()) -> ViewerPrincipal {
        .guest(GuestWatcher(identity: guest, page: nil, mayWatch: { live.isOn }, budget: budget,
                             joined: { _, _ in }, left: { _ in }))
    }

    private func connect(_ principal: ViewerPrincipal, maxBacklog: Int = 4_000_000,
                         keepAlive: TimeInterval = 60) throws -> InMemoryTransport {
        let transport = InMemoryTransport()
        try RFBClientSession(hub: hub, transport: transport, auth: .preAuthenticatedToken, kind: "web",
                             throttle: nil, principal: principal, maxBacklogBytes: maxBacklog,
                             guestKeepAlive: keepAlive).start()
        XCTAssertTrue(transport.waitStarted())
        return transport
    }

    /// Connect and open the picture as the page does.
    @discardableResult
    private func watch(_ principal: ViewerPrincipal) throws -> (pipe: InMemoryTransport, first: [RFBTranscript.Rect]) {
        let pipe = try connect(principal)
        _ = try RFBTranscript(transport: pipe).handshakeToken()
        pipe.deliver(RFBClientMessage.setEncodings(page).serialized() + refresh())
        return (pipe, try RFBTranscript(transport: pipe).update())
    }

    /// Let go of the pictures sent while others joined, each of which restarts the video for everyone.
    private func settle(_ pipes: InMemoryTransport...) throws {
        for pipe in pipes {
            while waitUntil(timeout: 0.15, { !pipe.unread.isEmpty }) { _ = try pipe.read(pipe.unread.count) }
        }
    }

    private func refresh(incremental: Bool = false) -> [UInt8] {
        RFBClientMessage.framebufferUpdateRequest(
            incremental: incremental, rect: RFBRect(x: 0, y: 0, width: 64, height: 128)).serialized()
    }

    private func status(in rects: [RFBTranscript.Rect]) throws -> RFBMirroirStatus {
        let rect = try XCTUnwrap(rects.first { $0.encoding == RFBEncoding.mirroirStatus })
        return try JSONDecoder().decode(RFBMirroirStatus.self, from: Data(rect.payload))
    }

    /// Everything that could drive the phone, as a client writes it.
    private func input() -> [UInt8] {
        RFBClientMessage.keyEvent(down: true, keysym: 0x61).serialized()
            + RFBClientMessage.keyEvent(down: false, keysym: 0x61).serialized()
            + RFBClientMessage.pointerEvent(buttonMask: 1, x: 10, y: 10).serialized()
            + RFBClientMessage.pointerEvent(buttonMask: 0, x: 10, y: 10).serialized()
            + RFBClientMessage.pointerEvent(buttonMask: 8, x: 10, y: 10).serialized()
            + RFBClientMessage.clientCutText("hello").serialized()
    }

    // MARK: - What a guest may send

    func testNothingAGuestSendsReachesThePhoneWhileTheOwnersViewerStillDrives() throws {
        let guest = try watch(watcher(priya)).pipe
        guest.deliver(input() + RFBClientMessage.keyEvent(down: true, keysym: 0xFFEB).serialized()
                      + RFBClientMessage.keyEvent(down: true, keysym: 0x31).serialized())
        Thread.sleep(forTimeInterval: 0.3)
        hub.input.waitUntilIdle()
        XCTAssertEqual(caller.calls, [])
        XCTAssertEqual(pasteboard.changeCount, 0, "the Mac's clipboard is untouched")
        XCTAssertFalse(guest.isClosed, "the picture goes on")

        let owner = try watch(.owner).pipe
        owner.deliver(input())
        XCTAssertTrue(waitUntil { !self.caller.calls.isEmpty }, "the same bytes from the owner do drive")
    }

    func testAGuestLeavingReleasesNothingTheOwnerHolds() throws {
        let guest = try watch(watcher(priya)).pipe
        guest.deliver(RFBClientMessage.pointerEvent(buttonMask: 1, x: 10, y: 10).serialized())
        hub.cutGuests(of: nil)
        XCTAssertTrue(waitUntil { guest.isClosed })
        hub.input.waitUntilIdle()
        XCTAssertEqual(caller.calls, [])
    }

    func testThePolicyNamesEveryMessage() {
        let area = RFBRect(x: 0, y: 0, width: 1, height: 1)
        XCTAssertEqual(GuestWatchPolicy.verdict(on: .framebufferUpdateRequest(incremental: true, rect: area)), .handle)
        XCTAssertEqual(GuestWatchPolicy.verdict(on: .framebufferUpdateRequest(incremental: false, rect: area)),
                       .handleWithinBudget)
        XCTAssertEqual(GuestWatchPolicy.verdict(on: .setEncodings([])), .handleWithinBudget)
        XCTAssertEqual(GuestWatchPolicy.verdict(on: .setPixelFormat(.bgra32)), .handleWithinBudget)
        XCTAssertEqual(GuestWatchPolicy.verdict(on: .keyEvent(down: true, keysym: 1)), .drop)
        XCTAssertEqual(GuestWatchPolicy.verdict(on: .clientCutText("x")), .drop)
    }

    func testAShareThatAsksTooMuchWaitsAndConnectingAgainGivesNothingBack() throws {
        let clock = ManualUptime()
        let budget = GuestRequestBudget(capacity: 6, secondsEach: 3600, uptime: { clock.now })
        let first = try watch(watcher(priya, budget: budget)).pipe
        first.deliver((0..<20).flatMap { _ in refresh() })
        Thread.sleep(forTimeInterval: 0.2)
        let asked = encoders.made?.keyframeRequests ?? 0
        XCTAssertLessThanOrEqual(asked, 6)
        let again = try connect(watcher(priya, budget: budget))
        _ = try RFBTranscript(transport: again).handshakeToken()
        again.deliver(RFBClientMessage.setEncodings(page).serialized() + refresh())
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(encoders.made?.keyframeRequests ?? 0, asked, "no more work for the encoder everyone shares")
        XCTAssertEqual(again.unread, [])
        XCTAssertFalse(again.isClosed)
        XCTAssertFalse(try watch(watcher(marc)).first.isEmpty, "another share has its own budget")
    }

    func testARequestThatHadToWaitIsCarriedOutInTheEnd() throws {
        let budget = GuestRequestBudget(capacity: 1, secondsEach: 1)
        XCTAssertNil(budget.take())
        let first = try watch(watcher(priya, budget: budget)).first
        XCTAssertEqual(first.first?.encoding, RFBEncoding.openH264, "the page gets its picture, later")
    }

    func testABudgetRefillsSlowlyAndNeverAboveItsSize() {
        let clock = ManualUptime()
        let budget = GuestRequestBudget(capacity: 2, secondsEach: 5, uptime: { clock.now })
        XCTAssertNil(budget.take())
        XCTAssertNil(budget.take())
        XCTAssertEqual(try XCTUnwrap(budget.take()), 5, accuracy: 0.01)
        clock.now += 4
        XCTAssertNotNil(budget.take())
        clock.now += 1.5
        XCTAssertNil(budget.take())
        clock.now += 1000
        XCTAssertNil(budget.take())
        XCTAssertNil(budget.take())
        XCTAssertNotNil(budget.take())
    }

    func testAGuestIsNeverSentUncompressedPixelsHoweverTheyAsk() throws {
        let ways: [(String, [UInt8])] = [
            ("without naming any encoding", refresh(incremental: true)),
            ("a whole picture, without naming any", refresh()),
            ("naming only raw", RFBClientMessage.setEncodings([RFBEncoding.raw]).serialized() + refresh()),
            ("naming video but not the page's status", RFBClientMessage.setEncodings([RFBEncoding.openH264]).serialized()
                + refresh()),
        ]
        for (index, (way, bytes)) in ways.enumerated() {
            let pipe = try connect(watcher(GuestIdentity(share: ShareID(), admission: UUID())))
            _ = try RFBTranscript(transport: pipe).handshakeToken()
            pipe.deliver(bytes)
            stream.publish(try ViewerFixtures.frame(sequence: UInt64(10 + index), shade: 0x90))
            Thread.sleep(forTimeInterval: 0.15)
            XCTAssertEqual(pipe.unread, [], way)
        }
    }

    func testAGuestWhosePixelFormatOnlyTakesUncompressedPixelsIsClosed() throws {
        let pipe = try connect(watcher(priya))
        _ = try RFBTranscript(transport: pipe).handshakeToken()
        let small = RFBPixelFormat(bitsPerPixel: 8, depth: 8, bigEndian: false, trueColour: true, redMax: 7, greenMax: 7,
                                   blueMax: 3, redShift: 0, greenShift: 3, blueShift: 6)
        pipe.deliver(RFBClientMessage.setPixelFormat(small).serialized()
            + RFBClientMessage.setEncodings([RFBEncoding.tight, RFBEncoding.jpegQualityLowest]).serialized() + refresh())
        stream.publish(try ViewerFixtures.frame(sequence: 40, shade: 0x90))
        XCTAssertTrue(waitUntil { pipe.isClosed })
        XCTAssertEqual(pipe.unread, [])
    }

    func testAGuestWhoTakesOnlyVideoIsClosedWhenThereIsNone() throws {
        hub = ViewerHub(stream: stream, bridge: bridge, caller: caller, dragMode: .handback, pasteboard: pasteboard,
                        pollInterval: .milliseconds(50), makeEncoder: { FailingVideoEncoder(output: $0) })
        let pipe = try connect(watcher(priya))
        _ = try RFBTranscript(transport: pipe).handshakeToken()
        pipe.deliver(RFBClientMessage.setEncodings([RFBEncoding.openH264, RFBEncoding.raw, RFBEncoding.mirroirStatus])
            .serialized() + refresh())
        XCTAssertTrue(waitUntil { pipe.isClosed })
        XCTAssertEqual(pipe.unread, [])
    }

    // MARK: - What a guest is shown

    func testAGuestIsToldOfThePauseButNotOfAgentsNorRefusals() throws {
        let guest = try watch(watcher(priya)).pipe
        let owner = try watch(.owner).pipe
        try settle(guest, owner)
        caller.refusals["press_key"] = "press_key is not allowed"
        hub.input.enqueue([.pressKey(key: "a", modifiers: [])], frameWindowSize: nil)
        hub.input.waitUntilIdle()
        hub.duringAgentCall { XCTAssertTrue(waitUntil { !owner.unread.isEmpty }, "the owner is told") }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(guest.unread, [], "the guest is not")

        bridge.setState(.paused)
        let rects = try RFBTranscript(transport: guest).update()
        let told = try status(in: rects)
        XCTAssertTrue(told.paused)
        XCTAssertNil(told.inputRefusal)
        XCTAssertFalse(told.agentDriving)
        XCTAssertEqual(rects.first { $0.encoding == RFBEncoding.desktopName }.map { String(decoding: $0.payload, as: UTF8.self) },
                       "iPhone — paused")
    }

    func testAGuestWhoJoinsWhileAnAgentDrivesIsNotTold() throws {
        let joined = hub.duringAgentCall {
            Result {
                let pipe = try connect(watcher(priya))
                XCTAssertEqual(try RFBTranscript(transport: pipe).handshakeToken().name, "iPhone")
                pipe.deliver(RFBClientMessage.setEncodings(page).serialized() + refresh())
                return try status(in: try RFBTranscript(transport: pipe).update())
            }
        }
        XCTAssertFalse(try joined.get().agentDriving)
    }

    func testTextThePhoneCopiedGoesToTheOwnerOnly() throws {
        let guest = try watch(watcher(priya)).pipe
        let owner = try watch(.owner).pipe
        try settle(guest, owner)
        pasteboard.receiveFromPhone("one-time code 123456")
        XCTAssertTrue(waitUntil { !owner.unread.isEmpty })
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(guest.unread, [])
    }

    func testAGuestLearnsNothingOfAWindowThatIsNotTheIPhones() throws {
        showsIPhone.isOn = false
        let pipe = try connect(watcher(priya))
        XCTAssertEqual(try pipe.read(12), Array("RFB 003.008\n".utf8))
        pipe.deliver(Array("RFB 003.008\n".utf8))
        XCTAssertEqual(try pipe.read(2), [1, RFBSecurityType.mirroirToken.rawValue])
        pipe.deliver([RFBSecurityType.mirroirToken.rawValue, 1])
        _ = try pipe.read(4)
        stream.publish(try ViewerFixtures.frame(sequence: 2))
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(pipe.unread, [], "not even its size")
        showsIPhone.isOn = true
        stream.publish(try ViewerFixtures.frame(sequence: 3))
        XCTAssertEqual(try RFBTranscript(transport: pipe).serverInit().width, 64)
    }

    /// Right after a switch back to the iPhone, the newest picture is still the other window's.
    func testAPictureIsJudgedByTheWindowItShowsAndNotByTheOneShownNow() throws {
        let other: CGWindowID = 9
        hub = ViewerHub(stream: stream, bridge: bridge, caller: caller, dragMode: .handback, pasteboard: pasteboard,
                        maySeeWindow: { CallerScope.rules == nil || $0 != other }, pollInterval: .milliseconds(50),
                        makeEncoder: { ScriptedVideoEncoder(output: $0) })
        let owner = try watch(.owner).pipe
        let video = try watch(watcher(priya)).pipe
        let pixels = try connect(watcher(marc))
        _ = try RFBTranscript(transport: pixels).handshakeToken()
        pixels.deliver(RFBClientMessage.setEncodings([RFBEncoding.hextile, RFBEncoding.desktopSize]).serialized() + refresh())
        XCTAssertTrue(waitUntil { !pixels.unread.isEmpty })
        try settle(owner, video, pixels)

        stream.publish(try ViewerFixtures.frame(sequence: 2, shade: 0x70, windowID: other))
        XCTAssertTrue(waitUntil { !owner.unread.isEmpty }, "the owner sees every window")
        for pipe in [video, pixels] { pipe.deliver(refresh() + refresh(incremental: true)) }
        let late = try connect(watcher(GuestIdentity(share: ShareID(), admission: UUID())))
        late.deliver(Array("RFB 003.008\n".utf8) + [RFBSecurityType.mirroirToken.rawValue, 1])
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(video.unread, [])
        XCTAssertEqual(pixels.unread, [])
        XCTAssertEqual(late.unread.count, 12 + 2 + 4, "the greeting only: not even its size")

        stream.publish(try ViewerFixtures.frame(sequence: 3, shade: 0x90))
        XCTAssertEqual(try RFBTranscript(transport: video).update().first?.encoding, RFBEncoding.openH264)
        XCTAssertTrue(waitUntil { !pixels.unread.isEmpty })
    }

    func testAWindowBelongsToTheTargetItWasReadFrom() throws {
        func target(_ name: String, type: String, window: CGWindowID) -> TargetContext {
            let bridge = StubBridge()
            bridge.windowInfo = WindowInfo(windowID: window, position: .zero, size: CGSize(width: 10, height: 10), pid: 1)
            return TargetContext(name: name, targetType: type, bundleID: nil, bridge: bridge, input: StubInput(),
                                 capture: StubCapture(), describer: StubDescriber(), recorder: StubRecorder())
        }
        let registry = TargetRegistry(targets: ["iphone": target("iphone", type: "iphone-mirroring", window: 7),
                                                "notes": target("notes", type: "macos-app", window: 9)],
                                      defaultName: "iphone")
        let shown = ActiveTargetWindowBridge(registry: registry)
        func guestSees(_ window: CGWindowID) -> Bool {
            CallerScope.withRules(watcher(priya).rules) { shown.maySee(window) }
        }
        XCTAssertFalse(guestSees(7), "not yet read from any target")
        XCTAssertEqual(shown.getWindowInfo()?.windowID, 7)
        XCTAssertTrue(registry.switchActive(to: "notes"))
        XCTAssertEqual(shown.getWindowInfo()?.windowID, 9)
        XCTAssertTrue(registry.switchActive(to: "iphone"))
        XCTAssertFalse(guestSees(9), "the iPhone is shown again, and this picture is not of it")
        XCTAssertTrue(guestSees(7))
        XCTAssertTrue(shown.maySee(9), "the owner sees every window")
    }

    func testAGuestWhoReadsSlowlyIsSentNoMorePixelsUntilTheyCatchUp() throws {
        let pipe = try connect(watcher(priya), maxBacklog: 64)
        _ = try RFBTranscript(transport: pipe).handshakeToken()
        pipe.holdsCompletions = true
        pipe.deliver(RFBClientMessage.setEncodings([RFBEncoding.hextile]).serialized() + refresh())
        XCTAssertTrue(waitUntil { !pipe.unread.isEmpty })
        let sent = pipe.unread.count
        pipe.deliver(refresh(incremental: true))
        stream.publish(try ViewerFixtures.frame(sequence: 2, shade: 0x90))
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(pipe.unread.count, sent)
        pipe.releaseCompletions()
        XCTAssertTrue(waitUntil { pipe.unread.count > sent }, "and the picture comes back without another frame")
    }

    func testAStillPictureKeepsTheGuestsConnectionInUse() throws {
        let guest = try connect(watcher(priya), keepAlive: 0.05)
        let owner = try connect(.owner, keepAlive: 0.05)
        _ = try RFBTranscript(transport: guest).handshakeToken()
        _ = try RFBTranscript(transport: owner).handshakeToken()
        XCTAssertTrue(waitUntil { guest.keepAlives > 2 })
        XCTAssertEqual(owner.keepAlives, 0)
        XCTAssertLessThanOrEqual(TimingConstants.sharingKeepAliveSeconds, 240, "a relay cuts after 600 quiet seconds")
    }

    // MARK: - How it ends

    func testEndingOneShareCutsItsGuestAtOnceAndNobodyElse() throws {
        let ended = try watch(watcher(priya)).pipe
        let other = try watch(watcher(marc)).pipe
        let owner = try watch(.owner).pipe
        try settle(ended, other, owner)
        XCTAssertEqual(Set(hub.guests), [priya, marc])
        hub.cutGuests(of: priya.share)
        XCTAssertTrue(waitUntil { ended.isClosed })
        XCTAssertTrue(ended.wasCut, "nothing already waiting to leave is sent")
        stream.publish(try ViewerFixtures.frame(sequence: 2, shade: 0x90))
        _ = try RFBTranscript(transport: other).update()
        _ = try RFBTranscript(transport: owner).update()
        XCTAssertEqual(ended.unread, [])
        XCTAssertEqual(hub.guests, [marc])
        hub.cutGuests(of: nil)
        XCTAssertTrue(waitUntil { other.isClosed })
        XCTAssertFalse(owner.isClosed)
    }

    func testASessionThatOpensAfterTheEndIsRefused() throws {
        let live = Switch()
        live.isOn = false
        let pipe = try connect(watcher(priya, live: live))
        pipe.deliver(Array("RFB 003.008\n".utf8))
        XCTAssertTrue(waitUntil { pipe.isClosed })
        XCTAssertEqual(hub.guests, [])
    }

    func testTheShareIsAskedAgainWhileTheGuestWatches() throws {
        let live = Switch()
        let first = try watch(watcher(priya, live: live)).pipe
        let second = try watch(watcher(marc)).pipe
        live.isOn = false
        XCTAssertTrue(waitUntil { first.wasCut })
        XCTAssertFalse(second.isClosed)
    }

    func testASecondPageOfAShareTakesTheFirstOnesPlace() throws {
        let first = try watch(watcher(priya)).pipe
        let other = try watch(watcher(marc)).pipe
        let second = try watch(watcher(priya)).pipe
        XCTAssertTrue(waitUntil { first.isClosed })
        XCTAssertTrue(first.wasCut, "one that reads nothing cannot stay")
        XCTAssertEqual(hub.guests.count, 2)
        try settle(second)
        stream.publish(try ViewerFixtures.frame(sequence: 2, shade: 0x90))
        _ = try RFBTranscript(transport: second).update()
        XCTAssertFalse(other.isClosed)
    }

    func testGuestsNeverTakeTheLastPlaceAndAFullHubStillLetsAGuestReload() throws {
        hub = makeHub(maxClients: 3)
        try watch(watcher(priya))
        try watch(watcher(marc))
        let third = try connect(watcher(GuestIdentity(share: ShareID(), admission: UUID())))
        third.deliver(Array("RFB 003.008\n".utf8))
        XCTAssertTrue(waitUntil { third.isClosed }, "the last place is the owner's")
        XCTAssertFalse(try watch(.owner).pipe.isClosed)
        XCTAssertFalse(try watch(watcher(priya)).pipe.isClosed, "a reload needs no new place")
    }

    // MARK: - Who is who

    func testAGuestIsNeverTheOwner() {
        let guest = watcher(priya)
        XCTAssertEqual(guest.rules?().level, CallerRules.lookOnly.level)
        XCTAssertNotNil(guest.isStillLetIn)
        XCTAssertNil(guest.authority)
        XCTAssertNil(ViewerPrincipal.owner.rules)
        XCTAssertNil(ViewerPrincipal.browser(isStillLetIn: { true }).rules)
    }
}

/// An uptime the test moves.
private final class ManualUptime: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 100
    var now: TimeInterval {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// An encoder that cannot run on this Mac.
private final class FailingVideoEncoder: VideoFrameEncoding, @unchecked Sendable {
    private let output: @Sendable (Result<EncodedVideoFrame, VideoEncodingError>) -> Void

    init(output: @escaping @Sendable (Result<EncodedVideoFrame, VideoEncodingError>) -> Void) { self.output = output }

    func encode(_ frame: WindowFrame) {
        output(.failure(.sessionCreationFailed(status: -1, width: frame.pixelWidth, height: frame.pixelHeight)))
    }
    func requestKeyframe() {}
    func invalidate() {}
}
