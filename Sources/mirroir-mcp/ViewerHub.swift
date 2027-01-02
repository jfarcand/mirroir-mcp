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
// ABOUTME: The live viewer's shared state: its clients, the one frame stream and H.264 encoder, the status every client sees.
// ABOUTME: Fans frames and encoded video out to clients, follows the agent's calls, the mirror's pause and the phone's clipboard.

import CoreGraphics
import Foundation
import HelperLib

/// The frame geometry viewer input is mapped through: a frame pixel to the
/// window point `tap` takes.
struct ViewerFrameGeometry: Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    /// The window's size in points when the frame was captured.
    let windowSize: CGSize
    let mapping: WindowPointMapping

    /// Whether a client's framebuffer of this size shows this geometry.
    func matches(width: Int, height: Int) -> Bool {
        width == pixelWidth && height == pixelHeight
    }
}

/// Shared sessions: every client sees the same screen and any of them may
/// drive. The hub holds no frame of its own: the stream keeps the latest one,
/// and each client copies what it needs.
///
/// Session accumulator: clients, the encoder, the geometry and the status are
/// under `lock`; clients are always called outside it. Encoding, mapping and
/// polling run on the hub's own queues, never on the stream's delivery queue
/// or the tool loop.
final class ViewerHub: GuestConnections, @unchecked Sendable {

    /// Whether `principal` may see the pictures of `window`: another target of this Mac than its
    /// iPhone takes everything. Asked about the window a picture shows, never about the one that
    /// shows now: right after a switch, the newest picture is still the other window's.
    func shows(_ window: CGWindowID, to principal: ViewerPrincipal) -> Bool {
        CallerScope.withRules(principal.rules) { maySeeWindow(window) }
    }

    /// The name every client's title bar starts with.
    static let baseName = "iPhone"

    /// How a press-and-drag reaches the phone.
    let dragMode: ViewerDragMode
    /// Where every client's input goes.
    let input: ViewerInputBridge

    private let stream: any WindowFrameStreaming
    private let bridge: any WindowBridging
    private let pasteboard: any PasteboardAccessing
    /// Asked whether text the phone copied may be read out to the viewers.
    private let caller: any ViewerToolCalling
    /// The tool whose permission text the phone copied needs before it goes to the viewers.
    static let copyTool = "read_clipboard"
    /// Asked whether the running client may see the window that shows now.
    private let maySeeWindow: @Sendable (CGWindowID) -> Bool
    private let pollInterval: DispatchTimeInterval
    private let makeEncoder: (@escaping @Sendable (Result<EncodedVideoFrame, VideoEncodingError>) -> Void)
        -> any VideoFrameEncoding
    private let encodeQueue = DispatchQueue(label: "mirroir.viewer.encode", qos: .userInteractive)
    private let mappingQueue = DispatchQueue(label: "mirroir.viewer.mapping", qos: .utility)
    private let pollQueue = DispatchQueue(label: "mirroir.viewer.poll", qos: .utility)

    private let lock = NSLock()
    private var table: ViewerClientTable
    private var subscription: WindowFrameSubscription?
    private var encoder: (any VideoFrameEncoding)?
    private var encoderBroken = false
    private var pendingEncode: WindowFrame?
    private var geometry: ViewerFrameGeometry?
    private var statusValue: RFBMirroirStatus
    private var agentCalls = 0
    private var pollTimer: DispatchSourceTimer?
    private var pasteboardCount = 0
    private var nextClientID: UInt64 = 0

    init(stream: any WindowFrameStreaming, bridge: any WindowBridging, caller: any ViewerToolCalling,
         dragMode: ViewerDragMode, pasteboard: any PasteboardAccessing = GeneralPasteboard(),
         maySeeWindow: @escaping @Sendable (CGWindowID) -> Bool = { _ in true },
         maxClients: Int = TimingConstants.viewerMaxClients,
         pollInterval: DispatchTimeInterval = .milliseconds(TimingConstants.viewerStatusPollMs),
         makeEncoder: @escaping (@escaping @Sendable (Result<EncodedVideoFrame, VideoEncodingError>) -> Void)
            -> any VideoFrameEncoding = { H264FrameEncoder(output: $0) }) {
        self.stream = stream
        self.bridge = bridge
        self.pasteboard = pasteboard
        self.caller = caller
        self.dragMode = dragMode
        self.maySeeWindow = maySeeWindow
        table = ViewerClientTable(maxClients: maxClients)
        self.pollInterval = pollInterval
        self.makeEncoder = makeEncoder
        statusValue = RFBMirroirStatus(agentDriving: false, hostFocusBorrowed: false, dragMode: dragMode,
                                       paused: false, inputRefusal: nil)
        input = ViewerInputBridge(caller: caller, pasteboard: pasteboard)
        input.observe(
            touchHeld: { [weak self] held in self?.update { $0.hostFocusBorrowed = held } },
            result: { [weak self] result in
                self?.update { $0.inputRefusal = result.isError && result != .pausedByMirroring ? result.text : nil }
            })
    }

    /// A fresh id for a client about to attach.
    func makeClientID() -> UInt64 {
        lock.withLock {
            nextClientID += 1
            return nextClientID
        }
    }

    // MARK: - Clients

    /// Add an authenticated client. The first one starts the frame stream.
    /// Returns false when there is no place for it, or its share is over. A
    /// guest takes the place of their own earlier session, which is closed.
    func attach(_ client: any ViewerHubClient) -> Bool {
        guard case .added(let first, let replaced) = lock.withLock({ table.add(client) }) else { return false }
        if first { startWatching() }
        client.principal.guest?.joined(client.clientID, replaced?.clientID)
        replaced?.replacedByAnother()
        return true
    }

    /// Remove a client. The last video client stops the encoder; the last
    /// client stops the stream and the polling.
    func detach(_ client: any ViewerHubClient) {
        var stoppedEncoder: (any VideoFrameEncoding)?
        var stoppedSubscription: WindowFrameSubscription?
        var stoppedTimer: DispatchSourceTimer?
        let wasAttached = lock.withLock { () -> Bool in
            guard table.remove(client.clientID) else { return false }
            if table.videoClients.isEmpty {
                stoppedEncoder = encoder
                encoder = nil
                pendingEncode = nil
            }
            guard table.isEmpty else { return true }
            stoppedSubscription = subscription
            stoppedTimer = pollTimer
            subscription = nil
            pollTimer = nil
            geometry = nil
            return true
        }
        if wasAttached { client.principal.guest?.left(client.clientID) }
        stoppedEncoder?.invalidate()
        stoppedTimer?.cancel()
        if let stoppedSubscription { stream.unsubscribe(stoppedSubscription) }
    }

    /// Close every client connected under the grant `grantID`.
    func revoke(grantID: String) {
        let revoked = lock.withLock { table.all.filter { $0.principal.authority?.grantID == grantID } }
        revoked.forEach { $0.authorityEnded() }
    }

    /// Cut every session of the share `share`, or of every share when it is
    /// nil. A session that joins after this asks `mayWatch` first, so the share must already be over.
    func cutGuests(of share: ShareID?) {
        let guests = lock.withLock { share.map { table.guests(of: $0) } ?? table.guests }
        guests.forEach { $0.cutOff() }
    }

    /// The guests watching now.
    var guests: [GuestIdentity] { lock.withLock { table.guests }.compactMap { $0.principal.guest?.identity } }

    /// Whether `guest` could join now.
    func hasPlace(for guest: GuestIdentity) -> Bool { lock.withLock { table.hasPlace(forGuestOf: guest.share) } }

    /// The page that shows the picture to the guest of `share` now: nil when
    /// none does, an empty name when it gave itself none.
    func guestPage(of share: ShareID) -> String? {
        lock.withLock { table.guests(of: share).first }?.principal.guest.map { $0.page ?? "" }
    }

    /// Ask `gate` again about the token every application connected with,
    /// and close those it no longer admits. Everyone else (the loopback
    /// viewer, VNC, guests) answers to `closeThoseNotLetIn`. The gate is asked outside the
    /// lock: verifying may fire revocation hooks that call `revoke`.
    func closeSessions(failing gate: AccessGate) {
        let held = lock.withLock { table.all.filter { $0.principal.authority != nil } }
        for client in held {
            guard let authority = client.principal.authority,
                  case .refused = gate.admit(bearer: authority.bearer) else { continue }
            client.authorityEnded()
        }
    }

    /// Close the browsers that signed out or were forgotten (every page open in one holds the same
    /// token), and the guests whose share is over. Asked outside the lock.
    private func closeThoseNotLetIn() {
        for client in lock.withLock({ table.all }) where client.principal.isStillLetIn?() == false {
            client.letInNoMore()
        }
    }

    /// Start or stop H.264 for a client. Returns false when the encoder
    /// cannot run, so the client is served pixels.
    func setVideo(_ enabled: Bool, for client: any ViewerHubClient) -> Bool {
        let accepted: Bool = lock.withLock {
            guard enabled else {
                table.videoClients.remove(client.clientID)
                return false
            }
            guard !encoderBroken, table.clients[client.clientID] != nil else { return false }
            table.videoClients.insert(client.clientID)
            if encoder == nil {
                encoder = makeEncoder { [weak self] result in self?.encoded(result) }
            }
            return true
        }
        if accepted { requestKeyframe() }
        return accepted
    }

    /// Make the next encoded frame a keyframe, encoding the latest frame again
    /// when the screen is still (ScreenCaptureKit sends nothing while idle).
    func requestKeyframe() {
        guard let encoder = lock.withLock({ encoder }) else { return }
        encoder.requestKeyframe()
        if let latest = stream.latestFrame {
            // A fresh timestamp: the encoder wants presentation times to rise.
            scheduleEncode(WindowFrame(
                pixelBuffer: latest.pixelBuffer, pixelWidth: latest.pixelWidth, pixelHeight: latest.pixelHeight,
                windowID: latest.windowID, windowSize: latest.windowSize, dirtyRects: latest.dirtyRects,
                sequence: latest.sequence, deliveredAt: DispatchTime.now().uptimeNanoseconds))
        }
    }

    /// The newest frame of the window, or nil before the first one.
    var latestFrame: WindowFrame? { stream.latestFrame }

    /// The geometry viewer input maps through, or nil before the first frame.
    var currentGeometry: ViewerFrameGeometry? { lock.withLock { geometry } }

    // MARK: - Status

    /// What the browser page's status pseudo-rectangle carries.
    var status: RFBMirroirStatus { lock.withLock { statusValue } }

    /// The desktop name every client's title bar shows.
    var desktopName: String { Self.desktopName(for: status) }

    /// "iPhone", with "agent driving" or "paused" when they apply.
    static func desktopName(for status: RFBMirroirStatus) -> String {
        var states: [String] = []
        if status.agentDriving { states.append("agent driving") }
        if status.paused { states.append("paused") }
        return states.isEmpty ? baseName : baseName + " — " + states.joined(separator: ", ")
    }

    /// Run `body`, an agent's tool call, showing every client that an agent
    /// is driving while it runs.
    func duringAgentCall<Value>(_ body: () -> Value) -> Value {
        lock.withLock { agentCalls += 1 }
        input.agentCallStarted()
        update { $0.agentDriving = true }
        defer {
            input.agentCallEnded()
            let driving = lock.withLock { () -> Bool in
                agentCalls -= 1
                return agentCalls > 0
            }
            update { $0.agentDriving = driving }
        }
        return body()
    }

    /// Apply `change` to the status and tell every client when it changed.
    func update(_ change: (inout RFBMirroirStatus) -> Void) {
        let changed: [any ViewerHubClient] = lock.withLock {
            var next = statusValue
            change(&next)
            guard next != statusValue else { return [] }
            statusValue = next
            return table.all
        }
        changed.forEach { $0.statusChanged() }
    }

    // MARK: - Frames

    private func startWatching() {
        let subscription = stream.subscribe { [weak self] event in self?.handle(event) }
        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now(), repeating: pollInterval)
        timer.setEventHandler { [weak self] in self?.poll() }
        let stale: (WindowFrameSubscription?, DispatchSourceTimer?) = lock.withLock {
            guard !table.isEmpty, self.subscription == nil else { return (subscription, timer) }
            self.subscription = subscription
            pollTimer = timer
            pasteboardCount = pasteboard.changeCount
            return (nil, nil)
        }
        if let unused = stale.0 {
            stream.unsubscribe(unused)
            timer.cancel()
        }
        // Also a cancelled one: releasing a timer that never ran stops the process.
        timer.resume()
    }

    /// Runs on the stream's delivery queue: note the frame and pass it on.
    private func handle(_ event: WindowFrameEvent) {
        guard case .frame(let frame) = event else {
            if case .state(let state) = event { DebugLog.log("viewer", "stream: \(state)") }
            return
        }
        let (targets, encode, remap): ([any ViewerHubClient], Bool, Bool) = lock.withLock {
            let remap = geometry.map {
                !$0.matches(width: frame.pixelWidth, height: frame.pixelHeight) || $0.windowSize != frame.windowSize
            } ?? true
            if remap {
                let full = CGRect(x: 0, y: 0, width: frame.pixelWidth, height: frame.pixelHeight)
                geometry = ViewerFrameGeometry(
                    pixelWidth: frame.pixelWidth, pixelHeight: frame.pixelHeight, windowSize: frame.windowSize,
                    mapping: WindowPointMapping(imageWidth: frame.pixelWidth, imageHeight: frame.pixelHeight,
                                                windowSize: frame.windowSize, contentBounds: full))
            }
            return (table.all, encoder != nil, remap)
        }
        if remap { refineMapping(frame) }
        if encode { scheduleEncode(frame) }
        targets.forEach { $0.frameAvailable() }
    }

    /// Detect Larger display borders on a new geometry's first frame, off the
    /// delivery queue, and map input through them from then on.
    private func refineMapping(_ frame: WindowFrame) {
        mappingQueue.async { [weak self] in
            let mapping = frame.pointMapping()
            self?.lock.withLock {
                guard let current = self?.geometry, current.matches(width: frame.pixelWidth, height: frame.pixelHeight),
                      current.windowSize == frame.windowSize else { return }
                self?.geometry = ViewerFrameGeometry(pixelWidth: frame.pixelWidth, pixelHeight: frame.pixelHeight,
                                                     windowSize: frame.windowSize, mapping: mapping)
            }
        }
    }

    /// Encode `frame` on the encode queue; a frame still waiting is replaced.
    private func scheduleEncode(_ frame: WindowFrame) {
        let start: Bool = lock.withLock {
            let idle = pendingEncode == nil
            pendingEncode = frame
            return idle
        }
        guard start else { return }
        encodeQueue.async { [weak self] in
            guard let self else { return }
            let (next, encoder): (WindowFrame?, (any VideoFrameEncoding)?) = self.lock.withLock {
                defer { self.pendingEncode = nil }
                return (self.pendingEncode, self.encoder)
            }
            if let next, let encoder { encoder.encode(next) }
        }
    }

    /// Runs on the encoder's output queue.
    private func encoded(_ result: Result<EncodedVideoFrame, VideoEncodingError>) {
        switch result {
        case .success(let frame):
            let targets: [any ViewerHubClient] = lock.withLock { table.takingVideo }
            targets.forEach { $0.encodedFrame(frame) }
        case .failure(let error):
            DebugLog.persist("viewer", "H.264 encoder: \(error)")
            guard case .sessionCreationFailed = error else { return }
            let (targets, broken): ([any ViewerHubClient], (any VideoFrameEncoding)?) = lock.withLock {
                encoderBroken = true
                let targets = table.takingVideo
                table.videoClients.removeAll()
                defer { encoder = nil }
                return (targets, encoder)
            }
            broken?.invalidate()
            targets.forEach { $0.videoUnavailable() }
        }
    }

    // MARK: - Polling

    /// Runs on the poll queue: browsers that signed out, the mirror's paused
    /// state, which the frame stream does not report, and text the phone copied.
    private func poll() {
        closeThoseNotLetIn()
        let paused = bridge.getState() == .paused
        update {
            // A refusal about the pause is stale once the phone is back.
            if $0.paused, !paused { $0.inputRefusal = nil }
            $0.paused = paused
        }
        let count = pasteboard.changeCount
        let changed: Bool = lock.withLock {
            guard count != pasteboardCount else { return false }
            pasteboardCount = count
            return true
        }
        // Sent to the viewers only as read_clipboard would read it.
        guard changed else { return }
        // Never to a guest: they see the screen, they are not handed what was copied.
        let targets = lock.withLock { table.all }.filter { client in
            client.principal.guest == nil
                && CallerScope.withRules(client.principal.rules) { caller.permits(Self.copyTool) }
        }
        guard !targets.isEmpty, case .remoteText(let text) = pasteboard.arrival() else { return }
        targets.forEach { $0.cutText(text) }
    }
}
