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
// ABOUTME: Test doubles for the live viewer: an in-memory transport, a frame stream the test feeds, a recording tool caller.
// ABOUTME: Plus a byte reader that waits for what a session sends, so RFB exchanges read like transcripts.

import CoreGraphics
import CoreVideo
import Foundation
import HelperLib
import XCTest
@testable import mirroir_mcp

/// Waits until `condition` holds, polling; false on timeout.
func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        Thread.sleep(forTimeInterval: 0.01)
    }
    return condition()
}

/// A transport with no socket: the test plays the client by calling
/// `deliver`, and reads what the session sent with `read`.
final class InMemoryTransport: ViewerTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [UInt8] = []
    private var receive: (@Sendable ([UInt8]) -> Void)?
    private var closedHandler: (@Sendable () -> Void)?
    private(set) var isClosed = false

    func start(receive: @escaping @Sendable ([UInt8]) -> Void, closed: @escaping @Sendable () -> Void) {
        lock.withLock {
            self.receive = receive
            closedHandler = closed
        }
    }

    /// Hold send completions, as a socket that has fallen behind does.
    var holdsCompletions = false
    private var held: [@Sendable () -> Void] = []

    func send(_ bytes: [UInt8], completion: @escaping @Sendable () -> Void) {
        let hold: Bool = lock.withLock {
            sent.append(contentsOf: bytes)
            if holdsCompletions { held.append(completion) }
            return holdsCompletions
        }
        if !hold { completion() }
    }

    /// Let every held send complete, and complete the next ones at once.
    func releaseCompletions() {
        let pending: [@Sendable () -> Void] = lock.withLock {
            holdsCompletions = false
            defer { held = [] }
            return held
        }
        pending.forEach { $0() }
    }

    private(set) var wasCut = false
    private(set) var keepAlives = 0

    func close() { end() }

    func cut() {
        lock.withLock { if !isClosed { wasCut = true } }
        end()
    }

    func keepAlive() { lock.withLock { keepAlives += 1 } }

    private func end() {
        let handler: (@Sendable () -> Void)? = lock.withLock {
            guard !isClosed else { return nil }
            isClosed = true
            defer {
                receive = nil
                closedHandler = nil
            }
            return closedHandler
        }
        handler?()
    }

    /// Send bytes as the client.
    func deliver(_ bytes: [UInt8]) {
        let handler = lock.withLock { receive }
        handler?(bytes)
    }

    /// Wait for the transport to be started by the session.
    func waitStarted() -> Bool { waitUntil { lock.withLock { receive != nil } } }

    /// Remove and return the next `count` bytes the session sent, waiting for them.
    func read(_ count: Int, timeout: TimeInterval = 5) throws -> [UInt8] {
        guard waitUntil(timeout: timeout, { lock.withLock { sent.count >= count } }) else {
            throw RFBTestError.truncated("wanted \(count) bytes, have \(lock.withLock { sent.count })")
        }
        return lock.withLock {
            let head = Array(sent.prefix(count))
            sent.removeFirst(count)
            return head
        }
    }

    /// Everything sent and not read yet.
    var unread: [UInt8] { lock.withLock { sent } }
}

/// A frame stream the test drives: frames are published by hand.
final class FedFrameStream: WindowFrameStreaming, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [UInt64: @Sendable (WindowFrameEvent) -> Void] = [:]
    private var next: UInt64 = 0
    private var latest: WindowFrame?
    let deliveryQueue = DispatchQueue(label: "test.viewer.stream")

    var subscriberCount: Int { lock.withLock { handlers.count } }

    /// Runs once, inside the next `subscribe`: what other clients do while the first one starts the stream.
    var duringSubscribe: (() -> Void)?

    func subscribe(_ handler: @escaping @Sendable (WindowFrameEvent) -> Void) -> WindowFrameSubscription {
        let meanwhile = duringSubscribe
        duringSubscribe = nil
        meanwhile?()
        let id: UInt64 = lock.withLock {
            next += 1
            handlers[next] = handler
            return next
        }
        return WindowFrameSubscription(id: id)
    }

    func unsubscribe(_ subscription: WindowFrameSubscription) {
        lock.withLock { _ = handlers.removeValue(forKey: subscription.id) }
    }

    var latestFrame: WindowFrame? { lock.withLock { latest } }
    var state: WindowStreamState { .starting }

    /// Make `frame` the latest and tell every subscriber, on the delivery queue.
    func publish(_ frame: WindowFrame) {
        let targets: [@Sendable (WindowFrameEvent) -> Void] = lock.withLock {
            latest = frame
            return Array(handlers.values)
        }
        deliveryQueue.sync { targets.forEach { $0(.frame(frame)) } }
    }
}

/// Records every tool call the viewer makes and answers with a scripted result.
final class RecordingToolCaller: ViewerToolCalling, @unchecked Sendable {
    struct Call: Equatable {
        let tool: String
        let arguments: [String: JSONValue]
        let frameWindowSize: CGSize?
    }

    private let lock = NSLock()
    private var log: [Call] = []
    private var bound: [CallerRules?] = []
    /// The rules in force at each call.
    var rules: [CallerRules?] { lock.withLock { bound } }
    /// The answer for a tool, by name; success otherwise.
    var refusals: [String: String] = [:]
    /// Tools the policy refuses for input that runs no tool call.
    var forbidden: Set<String> = []

    func permits(_ tool: String) -> Bool {
        lock.withLock { !forbidden.contains(tool) }
    }

    func call(tool: String, arguments: [String: JSONValue], frameWindowSize: CGSize?,
              admit: @escaping @Sendable () -> Bool) -> ViewerToolResult {
        guard admit() else { return .overtakenByAgent }
        return lock.withLock {
            log.append(Call(tool: tool, arguments: arguments, frameWindowSize: frameWindowSize))
            bound.append(CallerScope.rules?())
            if let refusal = refusals[tool] { return ViewerToolResult(text: refusal, isError: true) }
            return ViewerToolResult(text: "ok", isError: false)
        }
    }

    /// Recorded as a call to "resume", so tests see it in order with the rest.
    func resume(admit: @escaping @Sendable () -> Bool) -> ViewerToolResult {
        call(tool: "resume", arguments: [:], frameWindowSize: nil, admit: admit)
    }

    var calls: [Call] { lock.withLock { log } }
}

/// A pasteboard held in memory.
final class MemoryPasteboard: PasteboardAccessing, @unchecked Sendable {
    private let lock = NSLock()
    private var text: String?
    private var count = 0
    private var remote = false

    func string() -> String? { lock.withLock { text } }

    func replaceContents(with text: String) -> Bool {
        lock.withLock {
            self.text = text
            count += 1
            remote = false
        }
        return true
    }

    var changeCount: Int { lock.withLock { count } }

    func arrival() -> PasteboardArrival {
        lock.withLock {
            guard remote else { return .local }
            return text.map { .remoteText($0) } ?? .remoteWithoutText
        }
    }

    /// Text arriving from the phone through Universal Clipboard.
    func receiveFromPhone(_ text: String) {
        lock.withLock {
            self.text = text
            count += 1
            remote = true
        }
    }
}

/// An encoder that never runs, for hubs whose clients take pixels.
final class IdleVideoEncoder: VideoFrameEncoding, @unchecked Sendable {
    func encode(_ frame: WindowFrame) {}
    func requestKeyframe() {}
    func invalidate() {}
}

/// An encoder that answers each frame at once: a keyframe when one was
/// asked for (or for the first frame), a predicted frame otherwise.
final class ScriptedVideoEncoder: VideoFrameEncoding, @unchecked Sendable {
    private let lock = NSLock()
    private let output: @Sendable (Result<EncodedVideoFrame, VideoEncodingError>) -> Void
    private var keyframeNext = true
    private var started = false

    init(output: @escaping @Sendable (Result<EncodedVideoFrame, VideoEncodingError>) -> Void) {
        self.output = output
    }

    func encode(_ frame: WindowFrame) {
        let (key, fresh): (Bool, Bool) = lock.withLock {
            defer {
                keyframeNext = false
                started = true
            }
            return (keyframeNext, !started)
        }
        output(.success(EncodedVideoFrame(
            sequence: frame.sequence, windowID: frame.windowID, annexB: key ? [0, 0, 0, 1, 0x67] : [0, 0, 0, 1, 0x41], isKeyframe: key,
            startsNewContext: fresh, pixelWidth: frame.pixelWidth, pixelHeight: frame.pixelHeight,
            encodeSeconds: 0)))
    }

    private var requests = 0

    func requestKeyframe() {
        lock.withLock {
            keyframeNext = true
            requests += 1
        }
    }

    /// How many keyframes were asked for.
    var keyframeRequests: Int { lock.withLock { requests } }

    func invalidate() {}
}

/// Builders for viewer tests.
enum ViewerFixtures {
    static let password = "s3cretpw"
    static let serveToken = String(repeating: "5e", count: 32)

    /// The loopback viewer's access, with `token` let in through a link; it asks nobody.
    static func access(admitting token: String? = nil) -> ViewerAccess {
        let access = ViewerAccess(serveToken: serveToken, asking: SilentViewerAsker(),
                                  lockPath: { NSTemporaryDirectory() + "viewer-\(UUID().uuidString).lock" },
                                  makeToken: { token ?? ServeToken.generate() })
        if token != nil { _ = access.redeem(ViewerLink.code(serveToken: serveToken)) }
        return access
    }

    /// A frame of `width` x `height` pixels filled with one colour, over a window of half that size in points.
    static func frame(width: Int = 64, height: Int = 128, sequence: UInt64, shade: UInt8 = 0x40,
                      windowID: CGWindowID = 7) throws -> WindowFrame {
        try WindowFrameFixtures.frame(width: width, height: height, sequence: sequence, shade: shade, windowID: windowID)
    }

    /// A frame equal to `base` except one pixel at (`x`, `y`).
    static func frame(changing base: WindowFrame, x: Int, y: Int, sequence: UInt64) throws -> WindowFrame {
        let copy = try WindowFrameFixtures.pixelBuffer(width: base.pixelWidth, height: base.pixelHeight)
        CVPixelBufferLockBaseAddress(base.pixelBuffer, .readOnly)
        CVPixelBufferLockBaseAddress(copy, [])
        defer {
            CVPixelBufferUnlockBaseAddress(copy, [])
            CVPixelBufferUnlockBaseAddress(base.pixelBuffer, .readOnly)
        }
        if let from = CVPixelBufferGetBaseAddress(base.pixelBuffer), let to = CVPixelBufferGetBaseAddress(copy) {
            let rowBytes = CVPixelBufferGetBytesPerRow(copy)
            to.copyMemory(from: from, byteCount: rowBytes * base.pixelHeight)
            to.assumingMemoryBound(to: UInt8.self)[y * rowBytes + x * 4] ^= 0xFF
        }
        return WindowFrame(pixelBuffer: copy, pixelWidth: base.pixelWidth, pixelHeight: base.pixelHeight,
                           windowID: base.windowID, windowSize: base.windowSize, dirtyRects: [base.bounds],
                           sequence: sequence, deliveredAt: sequence * 33_000_000)
    }

    /// A hub over `stream` whose input goes to `caller`.
    static func hub(stream: FedFrameStream, caller: RecordingToolCaller, mode: ViewerDragMode = .handback,
                    bridge: any WindowBridging = LockedWindowBridge(),
                    pasteboard: any PasteboardAccessing = MemoryPasteboard()) -> ViewerHub {
        ViewerHub(stream: stream, bridge: bridge, caller: caller, dragMode: mode, pasteboard: pasteboard,
                  pollInterval: .milliseconds(50), makeEncoder: { _ in IdleVideoEncoder() })
    }
}

/// Reads RFB server messages off a transport.
struct RFBTranscript {
    let transport: InMemoryTransport

    func u8() throws -> UInt8 { try transport.read(1)[0] }

    func u16() throws -> Int {
        let bytes = try transport.read(2)
        return Int(bytes[0]) << 8 | Int(bytes[1])
    }

    func u32() throws -> Int {
        let bytes = try transport.read(4)
        return Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
    }

    func s32() throws -> Int32 { Int32(bitPattern: UInt32(try u32())) }

    /// Run the client side of a 3.8 handshake with VNC Authentication.
    /// Returns the ServerInit's width, height and name.
    func handshakeVNC(password: String) throws -> (width: Int, height: Int, name: String) {
        XCTAssertEqual(try transport.read(12), Array("RFB 003.008\n".utf8))
        transport.deliver(Array("RFB 003.008\n".utf8))
        XCTAssertEqual(try transport.read(2), [1, RFBSecurityType.vncAuthentication.rawValue])
        transport.deliver([RFBSecurityType.vncAuthentication.rawValue])
        let challenge = try transport.read(16)
        transport.deliver(try RFBVNCAuth.response(challenge: challenge, password: password))
        XCTAssertEqual(try u32(), 0, "SecurityResult OK")
        transport.deliver([1])
        return try serverInit()
    }

    /// Run the client side of the token path's handshake.
    func handshakeToken() throws -> (width: Int, height: Int, name: String) {
        XCTAssertEqual(try transport.read(12), Array("RFB 003.008\n".utf8))
        transport.deliver(Array("RFB 003.008\n".utf8))
        XCTAssertEqual(try transport.read(2), [1, RFBSecurityType.mirroirToken.rawValue])
        transport.deliver([RFBSecurityType.mirroirToken.rawValue])
        XCTAssertEqual(try u32(), 0)
        transport.deliver([1])
        return try serverInit()
    }

    func serverInit() throws -> (width: Int, height: Int, name: String) {
        let width = try u16()
        let height = try u16()
        _ = try transport.read(RFBPixelFormat.wireLength)
        let length = try u32()
        let name = String(decoding: try transport.read(length), as: UTF8.self)
        return (width, height, name)
    }

    /// One FramebufferUpdate's rectangles: header and payload length.
    struct Rect {
        let rect: RFBRect
        let encoding: Int32
        let payload: [UInt8]
    }

    /// Read a FramebufferUpdate whose rectangles are Raw at 32 bpp or
    /// length-prefixed pseudo-encodings this server sends.
    func update() throws -> [Rect] {
        XCTAssertEqual(try u8(), RFBServerMessageType.framebufferUpdate.rawValue)
        _ = try u8()
        let count = try u16()
        var rects: [Rect] = []
        for _ in 0..<count {
            let rect = RFBRect(x: try u16(), y: try u16(), width: try u16(), height: try u16())
            let encoding = try s32()
            let payload: [UInt8]
            switch encoding {
            case RFBEncoding.raw:
                payload = try transport.read(rect.width * rect.height * 4)
            case RFBEncoding.desktopName, RFBEncoding.mirroirStatus:
                let length = try u32()
                payload = try transport.read(length)
            case RFBEncoding.openH264:
                let header = try transport.read(8)
                let length = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
                payload = header + (try transport.read(length))
            case RFBEncoding.desktopSize:
                payload = []
            case RFBEncoding.extendedDesktopSize:
                let header = try transport.read(4)
                payload = header + (try transport.read(Int(header[0]) * RFBScreen.wireLength))
            default:
                throw RFBTestError.truncated("unexpected encoding \(encoding)")
            }
            rects.append(Rect(rect: rect, encoding: encoding, payload: payload))
        }
        return rects
    }
}

/// Answers no question: a real dialog would wait for a click no test makes.
struct SilentViewerAsker: ViewerApprovalAsking {
    func ask(_ question: ViewerApprovalQuestion, call: MCPCallControl) -> ViewerApprovalAnswer { .unanswered }
}
