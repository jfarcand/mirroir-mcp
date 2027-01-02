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
// ABOUTME: One viewer client over any transport: the RFB handshake (with the password brake), then its messages and input.
// ABOUTME: Waits for a first frame before ServerInit, joins the hub once authenticated, and releases held input when it leaves.

import CoreGraphics
import Foundation
import HelperLib

/// The server side of one RFB connection. Every field below `queue` is
/// confined to `queue`; the transport and the hub reach it only through
/// `queue.async`. Frame serving lives in `RFBClientSession+Frames`.
final class RFBClientSession: ViewerHubClient, @unchecked Sendable {

    /// Where the connection stands.
    enum Phase: Equatable {
        /// The password brake refused it; answer the version, then close.
        case refusing(reason: String)
        /// Authenticating, or waiting for the first frame before ServerInit.
        case handshaking
        /// ServerInit sent: client messages flow.
        case established
        case closed
    }

    let clientID: UInt64
    /// The OAuth access token the session was opened with; the session ends with it.
    let authority: ViewerSessionAuthority?
    /// Whether the browser of a loopback session is still let in; the session ends once it is not.
    let isStillLetIn: (@Sendable () -> Bool)?
    /// How the client is named in the log: "vnc" or "web".
    let kind: String
    let hub: ViewerHub
    let transport: any ViewerTransport
    let queue: DispatchQueue
    private let throttle: AuthThrottle?
    private let firstFrameTimeout: TimeInterval
    private let handshakeTimeout: TimeInterval
    private let maxBacklogBytes: Int

    // Confined to `queue`.
    var phase = Phase.handshaking
    private var handshake: RFBHandshake?
    private var pendingBytes: [UInt8] = []
    private var attemptOpen = false
    private var attached = false
    private var waitingSince: TimeInterval?
    private var parser = RFBClientMessageParser()
    private var keys = RFBModifierTracker()
    private var pointer: ViewerPointerTracker
    var converter: RFBPixelConverter
    var capabilities = RFBClientCapabilities()
    var framebufferWidth = 0
    var framebufferHeight = 0
    var updateRequested = false
    var fullRefreshRequested = false
    var baseline: ViewerTileBaseline?
    var lastSentSequence: UInt64 = 0
    var videoActive = false
    var needsKeyframe = true
    var keyframeAsked = false
    var videoFresh = true
    var sentName: String?
    var sentStatus: RFBMirroirStatus?
    var pendingPseudo: [RFBEncodedRect] = []
    let tileSize: Int

    private let flags = NSLock()
    private var frameWorkScheduled = false
    private var bytesInFlight = 0

    init(hub: ViewerHub, transport: any ViewerTransport, auth: RFBAuthMode, kind: String,
         throttle: AuthThrottle?, authority: ViewerSessionAuthority? = nil,
         isStillLetIn: (@Sendable () -> Bool)? = nil,
         firstFrameTimeout: TimeInterval = TimeInterval(TimingConstants.viewerFirstFrameTimeoutSeconds),
         handshakeTimeout: TimeInterval = TimeInterval(TimingConstants.viewerHandshakeTimeoutSeconds),
         maxBacklogBytes: Int = TimingConstants.viewerMaxSendBacklogBytes,
         tileSize: Int = TimingConstants.viewerTileSize) throws {
        clientID = hub.makeClientID()
        self.authority = authority
        self.isStillLetIn = isStillLetIn
        self.hub = hub
        self.transport = transport
        self.kind = kind
        self.throttle = throttle
        self.firstFrameTimeout = firstFrameTimeout
        self.handshakeTimeout = handshakeTimeout
        self.maxBacklogBytes = maxBacklogBytes
        self.tileSize = tileSize
        queue = DispatchQueue(label: "mirroir.viewer.client.\(clientID)")
        pointer = ViewerPointerTracker(mode: hub.dragMode)
        converter = try RFBPixelConverter(format: .bgra32)
        handshake = try RFBHandshake(
            auth: auth, serverInit: RFBServerInit(width: 0, height: 0, pixelFormat: .bgra32, name: ViewerHub.baseName))
    }

    /// Greet the client and start reading.
    func start() {
        queue.async { [self] in
            if let throttle {
                switch throttle.begin() {
                case .admitted: attemptOpen = true
                case .refused(let reason, _): phase = .refusing(reason: reason)
                }
            } else if !hub.attach(self) {
                phase = .refusing(reason: "the viewer already serves its most clients")
            } else {
                attached = true
            }
            send(RFBHandshake.greeting)
            transport.start(
                // The transport owns the session until the pipe ends, when it
                // drops both handlers.
                receive: { bytes in self.queue.async { self.received(bytes) } },
                closed: { self.queue.async { self.close(reason: "client closed") } })
            queue.asyncAfter(deadline: .now() + handshakeTimeout) { [weak self] in
                guard let self, self.phase != .established, self.phase != .closed else { return }
                self.close(reason: "handshake not finished in \(Int(self.handshakeTimeout)) s")
            }
        }
    }

    // MARK: - Bytes in

    private func received(_ bytes: [UInt8]) {
        switch phase {
        case .closed:
            return
        case .refusing(let reason):
            pendingBytes.append(contentsOf: bytes)
            refuse(reason)
        case .handshaking:
            pendingBytes.append(contentsOf: bytes)
            advanceHandshake()
        case .established:
            parser.append(bytes)
            readMessages()
        }
    }

    /// Answer the client's version with a refusal it can read, then close.
    private func refuse(_ reason: String) {
        guard pendingBytes.count >= RFBProtocolVersion.wireLength else { return }
        let version = (try? RFBProtocolVersion.negotiate(
            clientMessage: Array(pendingBytes.prefix(RFBProtocolVersion.wireLength)))) ?? .v3_8
        send(RFBHandshakeMessage.connectionFailed(version: version, reason: reason))
        DebugLog.persist("viewer", "\(kind) client \(clientID) refused: \(reason)")
        close(reason: reason)
    }

    /// Feed buffered bytes to the handshake one at a time, holding the
    /// ClientInit byte until a frame gives the framebuffer its size.
    func advanceHandshake() {
        while phase == .handshaking, !pendingBytes.isEmpty, var machine = handshake {
            if case .awaitingClientInit = machine.state {
                guard let frame = hub.latestFrame else {
                    awaitFirstFrame()
                    return
                }
                machine.serverInit = RFBServerInit(width: frame.pixelWidth, height: frame.pixelHeight,
                                                   pixelFormat: .bgra32, name: hub.desktopName)
                framebufferWidth = frame.pixelWidth
                framebufferHeight = frame.pixelHeight
                sentName = machine.serverInit.name
            }
            let wasAwaitingAuth: Bool
            if case .awaitingAuthResponse = machine.state { wasAwaitingAuth = true } else { wasAwaitingAuth = false }
            let output = machine.receive([pendingBytes.removeFirst()])
            handshake = machine
            switch output.outcome {
            case .failed(let reason)?:
                fail(reply: output.reply, reason: reason, wrongPassword: wasAwaitingAuth)
                return
            case .established(let start)?:
                send(output.reply)
                establish(leftover: start.leftover + pendingBytes)
                return
            case nil:
                send(output.reply)
                if wasAwaitingAuth, case .awaitingClientInit = machine.state { authenticated() }
            }
        }
    }

    private func authenticated() {
        attemptOpen = false
        throttle?.end(.succeeded)
        guard hub.attach(self) else {
            close(reason: "the viewer already serves its most clients")
            return
        }
        attached = true
    }

    private func awaitFirstFrame() {
        guard waitingSince == nil else { return }
        waitingSince = ProcessInfo.processInfo.systemUptime
        queue.asyncAfter(deadline: .now() + firstFrameTimeout) { [weak self] in
            guard let self, self.phase == .handshaking else { return }
            self.close(reason: "no frame of the window within \(Int(self.firstFrameTimeout)) s")
        }
    }

    private func fail(reply: [UInt8], reason: String, wrongPassword: Bool) {
        guard wrongPassword, let throttle else {
            send(reply)
            close(reason: reason)
            return
        }
        attemptOpen = false
        let delay = throttle.end(.failed)
        DebugLog.persist("viewer", "\(kind) client \(clientID): wrong VNC password")
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.send(reply)
            self?.close(reason: reason)
        }
    }

    private func establish(leftover: [UInt8]) {
        pendingBytes = []
        phase = .established
        DebugLog.persist("viewer", "\(kind) client \(clientID) connected at \(framebufferWidth)x\(framebufferHeight)")
        parser.append(leftover)
        readMessages()
        frameAvailable()
    }

    // MARK: - Messages

    private func readMessages() {
        do {
            while phase == .established, let message = try parser.next() {
                handle(message)
            }
        } catch {
            close(reason: "protocol error: \(error)")
        }
    }

    private func handle(_ message: RFBClientMessage) {
        switch message {
        case .setPixelFormat(let format):
            do {
                converter = try RFBPixelConverter(format: format)
                baseline = nil
            } catch {
                close(reason: "pixel format refused: \(error)")
            }
        case .setEncodings(let encodings):
            DebugLog.persist("viewer", "\(kind) client \(clientID) encodings: \(encodings)")
            capabilities = RFBClientCapabilities(encodings: encodings)
            // H.264 frames depend on the ones before them, so only a client
            // that takes every frame (mirroir's page) gets video; a client
            // asking frame by frame would need a keyframe per round trip.
            let wantsVideo = capabilities.openH264 && capabilities.mirroirStatus
            if wantsVideo != videoActive {
                videoActive = hub.setVideo(wantsVideo, for: self)
                needsKeyframe = true
                keyframeAsked = videoActive
                videoFresh = true
            }
            baseline = nil
        case .framebufferUpdateRequest(let incremental, _):
            updateRequested = true
            if !incremental {
                requestFullRefresh()
            }
            serveFrame()
        case .keyEvent(let down, let keysym):
            if let action = keys.handle(keysym: keysym, down: down) {
                hub.input.enqueue([Self.inputAction(for: action)], frameWindowSize: nil, authority: authority)
            }
        case .pointerEvent(let mask, let x, let y):
            pointerEvent(mask: mask, x: x, y: y)
        case .clientCutText(let text):
            hub.input.enqueue([.pasteboard(text)], frameWindowSize: nil, authority: authority)
        case .setDesktopSize:
            pendingPseudo.append(RFBPseudoRect.desktopSizeRefusal(width: framebufferWidth, height: framebufferHeight))
            sendPseudoNow()
        }
    }

    private func pointerEvent(mask: UInt8, x: Int, y: Int) {
        guard let geometry = hub.currentGeometry,
              geometry.matches(width: framebufferWidth, height: framebufferHeight) else {
            // The client points at a frame of a size the window no longer has.
            hub.input.enqueue(pointer.reset(), frameWindowSize: nil, authority: authority)
            return
        }
        let point = geometry.mapping.windowPoint(pixelX: Double(x), pixelY: Double(y))
        let actions = pointer.handle(mask: mask, point: point, time: ProcessInfo.processInfo.systemUptime)
        hub.input.enqueue(actions, frameWindowSize: geometry.windowSize, authority: authority)
    }

    /// The viewer action for a key action.
    static func inputAction(for action: RFBKeyAction) -> ViewerInputAction {
        switch action {
        case .type(let text):
            return .type(text)
        case .press(let key, let modifiers):
            let name: String
            switch key {
            case .character(let character): name = String(character)
            case .named(let named): name = named.rawValue
            }
            return .pressKey(key: name, modifiers: modifiers.map(\.rawValue))
        case .home: return .home
        case .appSwitcher: return .appSwitcher
        case .spotlight: return .spotlight
        case .resume: return .resume
        }
    }

    // MARK: - Bytes out

    /// Send bytes, counting them until the transport says they left.
    func send(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, phase != .closed else { return }
        flags.withLock { bytesInFlight += bytes.count }
        let count = bytes.count
        transport.send(bytes) { [weak self] in
            self?.flags.withLock { self?.bytesInFlight -= count }
        }
    }

    /// Whether the socket has fallen too far behind for another video frame.
    var isBackedUp: Bool { flags.withLock { bytesInFlight > maxBacklogBytes } }

    /// Schedule frame work on `queue` once, however many notices arrive.
    func scheduleFrameWork(_ work: @escaping @Sendable (RFBClientSession) -> Void) {
        let schedule: Bool = flags.withLock {
            guard !frameWorkScheduled else { return false }
            frameWorkScheduled = true
            return true
        }
        guard schedule else { return }
        queue.async { [self] in
            flags.withLock { frameWorkScheduled = false }
            work(self)
        }
    }

    // MARK: - End

    /// Close the connection, give back what the client held, and leave the hub.
    func close(reason: String) {
        guard phase != .closed else { return }
        phase = .closed
        if attemptOpen {
            attemptOpen = false
            throttle?.end(.abandoned)
        }
        keys.reset()
        hub.input.enqueue(pointer.reset(), frameWindowSize: nil, authority: authority)
        transport.close()
        if attached {
            attached = false
            hub.detach(self)
        }
        DebugLog.persist("viewer", "\(kind) client \(clientID) closed: \(reason)")
    }

    // MARK: - ViewerHubClient

    func frameAvailable() {
        scheduleFrameWork { $0.serveFrame() }
    }

    func encodedFrame(_ frame: EncodedVideoFrame) {
        queue.async { [self] in sendVideo(frame) }
    }

    func videoUnavailable() {
        queue.async { [self] in
            videoActive = false
            baseline = nil
            serveFrame()
        }
    }

    func statusChanged() {
        queue.async { [self] in sendPseudoNow() }
    }

    func cutText(_ text: String) {
        queue.async { [self] in
            guard phase == .established else { return }
            send(RFBServerMessage.serverCutText(text))
        }
    }

    func authorityEnded() {
        queue.async { [self] in close(reason: "its access token expired or was revoked") }
    }

    func browserForgotten() {
        queue.async { [self] in close(reason: "its browser signed out") }
    }
}
