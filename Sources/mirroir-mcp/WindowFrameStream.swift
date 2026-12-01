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
// ABOUTME: The process's one live stream of the target window: started by the first subscriber, stopped by the last.
// ABOUTME: Follows resize, rotation and target switches by polling the bridge, restarts with backoff, never writes WindowSizeLedger.

import CoreGraphics
import CoreVideo
import Foundation
import HelperLib

/// Production `WindowFrameStreaming`.
///
/// Three queues, each with one job:
/// - `controlQueue` opens, resizes and stops the capture and polls the window
///   geometry. Every capture call blocks it, so lifecycle steps never overlap.
/// - `deliveryQueue` receives the capture's samples and calls the subscribers,
///   frames and state changes in one order.
/// - Callers subscribe and unsubscribe from any thread.
///
/// Shared state (subscribers, the active capture, the latest frame, the
/// counters) lives under `lock`, and subscribers are always called outside it.
/// Each opened capture gets a new generation; samples or a stop reported by
/// an older one are ignored, so a target switch never mixes two windows.
///
/// The stream only reads the window. It does not write `WindowSizeLedger`:
/// the agent's stale-coordinate check stays tied to what the agent saw.
final class WindowFrameStream: WindowFrameStreaming, @unchecked Sendable {

    /// What the stream counted since it was made.
    struct Counters: Equatable, Sendable {
        /// Complete frames delivered to subscribers.
        var delivered = 0
        /// Idle samples: nothing changed, the latest frame stands.
        var idle = 0
        /// Samples without usable pixels (blank, suspended, started, stopped).
        var incomplete = 0
        /// Complete frames of a size the stream was no longer configured for
        /// (arriving after a resize completed), dropped.
        var staleSize = 0
        /// Captures opened.
        var opened = 0
        /// Opens refused, after their brief retries, and streams that stopped by themselves.
        var failures = 0
    }

    private struct ActiveCapture {
        let generation: UInt64
        let windowID: CGWindowID
        /// The window size the capture is configured for, and its pixel size;
        /// zero pixels while the capture is opening and its size is unknown.
        var windowSize: CGSize
        var pixelWidth: Int
        var pixelHeight: Int
        /// Pixels per point while a resize is in flight. Frames of either
        /// size may arrive then, and the first frame of the new size may be
        /// the only one a still screen sends, so none is dropped.
        var resizingScale: Double?

        /// The window size a frame of this pixel size shows, or nil for a
        /// frame of a size the capture no longer produces.
        func windowSize(width: Int, height: Int) -> CGSize? {
            if pixelWidth == 0 || (width == pixelWidth && height == pixelHeight) { return windowSize }
            guard let scale = resizingScale, scale > 0 else { return nil }
            return CGSize(width: Double(width) / scale, height: Double(height) / scale)
        }
    }

    private let bridge: any WindowBridging
    private let opener: any WindowCaptureSessionOpening
    private let maxFps: Int
    private let pollInterval: DispatchTimeInterval
    private let restartBaseDelay: Double
    private let restartMaxDelay: Double
    private let briefAttempts: Int
    private let briefDelay: TimeInterval
    private let controlQueue = DispatchQueue(label: "mirroir.viewer.stream.control")
    let deliveryQueue = DispatchQueue(label: "mirroir.viewer.stream.delivery", qos: .userInteractive)

    private let lock = NSLock()
    private var subscribers: [UInt64: @Sendable (WindowFrameEvent) -> Void] = [:]
    private var nextSubscription: UInt64 = 0
    private var active: ActiveCapture?
    private var latest: WindowFrame?
    private var currentState: WindowStreamState = .stopped
    private var sequence: UInt64 = 0
    private var generation: UInt64 = 0
    private var counts = Counters()

    // Confined to `controlQueue`.
    private var session: (any WindowCaptureSession)?
    private var timer: DispatchSourceTimer?
    private var consecutiveFailures = 0
    private var retryAt: DispatchTime = .now()

    init(bridge: any WindowBridging,
         opener: any WindowCaptureSessionOpening = ScreenCaptureKitFrameSessionOpener(),
         maxFps: Int = EnvConfig.viewerMaxFps,
         pollInterval: DispatchTimeInterval = .milliseconds(TimingConstants.viewerGeometryPollMs),
         restartBaseDelay: Double = Double(TimingConstants.viewerRestartBaseDelayMs) / 1000,
         restartMaxDelay: Double = Double(TimingConstants.viewerRestartMaxDelayMs) / 1000,
         briefAttempts: Int = ScreenCaptureKitShot.briefFailureAttempts,
         briefDelay: TimeInterval = ScreenCaptureKitShot.briefFailureDelay) {
        self.bridge = bridge
        self.opener = opener
        self.maxFps = maxFps
        self.pollInterval = pollInterval
        self.restartBaseDelay = restartBaseDelay
        self.restartMaxDelay = restartMaxDelay
        self.briefAttempts = briefAttempts
        self.briefDelay = briefDelay
    }

    var latestFrame: WindowFrame? { lock.withLock { latest } }

    var state: WindowStreamState { lock.withLock { currentState } }

    /// What the stream counted so far.
    var counters: Counters { lock.withLock { counts } }

    func subscribe(_ handler: @escaping @Sendable (WindowFrameEvent) -> Void) -> WindowFrameSubscription {
        let (id, wasEmpty): (UInt64, Bool) = lock.withLock {
            nextSubscription += 1
            let wasEmpty = subscribers.isEmpty
            subscribers[nextSubscription] = handler
            return (nextSubscription, wasEmpty)
        }
        // The greeting goes through the delivery queue, so it reaches the
        // handler before any frame delivered after it.
        deliveryQueue.async { [self] in
            let greeting: (WindowStreamState, WindowFrame?)? = lock.withLock {
                subscribers[id] == nil ? nil : (currentState, latest)
            }
            guard let (state, frame) = greeting else { return }
            handler(.state(state))
            if let frame { handler(.frame(frame)) }
        }
        if wasEmpty { controlQueue.async { [self] in reconcile() } }
        return WindowFrameSubscription(id: id)
    }

    func unsubscribe(_ subscription: WindowFrameSubscription) {
        let nowEmpty: Bool = lock.withLock {
            guard subscribers.removeValue(forKey: subscription.id) != nil else { return false }
            return subscribers.isEmpty
        }
        if nowEmpty { controlQueue.async { [self] in reconcile() } }
    }

    // MARK: - Lifecycle (control queue)

    /// Start polling when someone listens, stop everything when nobody does.
    /// Idempotent, so a subscribe and an unsubscribe racing each other settle
    /// on whatever the subscriber list says when this runs.
    private func reconcile() {
        let wanted = lock.withLock { !subscribers.isEmpty }
        if wanted, timer == nil {
            publish(.starting)
            consecutiveFailures = 0
            retryAt = .now()
            let source = DispatchSource.makeTimerSource(queue: controlQueue)
            source.schedule(deadline: .now(), repeating: pollInterval)
            source.setEventHandler { [weak self] in self?.poll() }
            timer = source
            source.resume()
        } else if !wanted, let source = timer {
            source.cancel()
            timer = nil
            closeSession()
            lock.withLock { latest = nil }
            publish(.stopped)
        }
    }

    /// Follow the window: open, resize, switch or close the capture to match it.
    private func poll() {
        guard lock.withLock({ !subscribers.isEmpty }) else { return }
        guard let info = bridge.getWindowInfo(), info.windowID != 0 else {
            if session != nil { closeSession() }
            lock.withLock { latest = nil }
            if state != .noWindow { publish(.noWindow) }
            return
        }
        let current = lock.withLock { active }
        if let current, session != nil {
            if current.windowID != info.windowID {
                closeSession()
                open(info)
            } else if current.windowSize != info.size {
                resize(to: info)
            }
            return
        }
        guard DispatchTime.now() >= retryAt else { return }
        open(info)
    }

    private func open(_ info: WindowInfo) {
        // Frames may arrive before the start completes: they are accepted
        // at whatever size they have.
        let nextGeneration = lock.withLock { () -> UInt64 in
            generation += 1
            active = ActiveCapture(generation: generation, windowID: info.windowID, windowSize: info.size,
                                   pixelWidth: 0, pixelHeight: 0, resizingScale: nil)
            return generation
        }
        let callbacks = WindowCaptureCallbacks(
            sample: { [weak self] sample in self?.receive(sample, generation: nextGeneration) },
            stopped: { [weak self] message in
                guard let self else { return }
                self.controlQueue.async { self.streamStopped(message, generation: nextGeneration) }
            })
        var attempt = 1
        var result = opener.open(windowID: info.windowID, maxFps: maxFps, queue: deliveryQueue, callbacks: callbacks)
        while attempt < briefAttempts, case .failed(_, true) = result.answer {
            Thread.sleep(forTimeInterval: briefDelay)
            attempt += 1
            result = opener.open(windowID: info.windowID, maxFps: maxFps, queue: deliveryQueue, callbacks: callbacks)
        }
        switch result.answer {
        case .running(let width, let height):
            guard let opened = result.session else {
                lock.withLock { active = nil }
                return
            }
            session = opened
            consecutiveFailures = 0
            lock.withLock {
                counts.opened += 1
                active?.pixelWidth = width
                active?.pixelHeight = height
            }
            publish(.streaming(windowID: info.windowID, pixelWidth: width, pixelHeight: height))
        case .notShareable:
            lock.withLock { active = nil }
            fail(.notShareable)
        case .failed(let message, _):
            lock.withLock { active = nil }
            fail(.startRefused(message))
        }
    }

    private func resize(to info: WindowInfo) {
        guard let session else { return }
        lock.withLock {
            guard let current = active, current.windowSize.width > 0, current.pixelWidth > 0 else { return }
            active?.resizingScale = Double(current.pixelWidth) / current.windowSize.width
        }
        switch session.resize() {
        case .running(let width, let height):
            let windowID: CGWindowID? = lock.withLock {
                active?.windowSize = info.size
                active?.pixelWidth = width
                active?.pixelHeight = height
                active?.resizingScale = nil
                return active?.windowID
            }
            guard let windowID else { return }
            publish(.streaming(windowID: windowID, pixelWidth: width, pixelHeight: height))
        case .notShareable, .failed:
            // The capture could not follow the window: start a fresh one.
            closeSession()
            open(info)
        }
    }

    private func streamStopped(_ message: String, generation stopped: UInt64) {
        guard lock.withLock({ active?.generation == stopped }) else { return }
        DebugLog.log("WindowFrameStream", "stream stopped: \(message)")
        closeSession()
        fail(.stoppedWithError(message))
    }

    private func fail(_ failure: WindowStreamFailure) {
        consecutiveFailures += 1
        let delay = min(restartBaseDelay * pow(2, Double(consecutiveFailures - 1)), restartMaxDelay)
        retryAt = .now() + delay
        lock.withLock { counts.failures += 1 }
        DebugLog.log("WindowFrameStream", "\(failure); next attempt in \(delay) s")
        publish(.failed(failure))
    }

    private func closeSession() {
        lock.withLock { active = nil }
        session?.stop()
        session = nil
    }

    // MARK: - Delivery

    private func publish(_ state: WindowStreamState) {
        lock.withLock { currentState = state }
        deliveryQueue.async { [self] in
            // Re-read under the delivery order, so a later state published
            // meanwhile is not overtaken by this one.
            let handlers: [@Sendable (WindowFrameEvent) -> Void] = lock.withLock {
                currentState == state ? Array(subscribers.values) : []
            }
            handlers.forEach { $0(.state(state)) }
        }
    }

    /// A capture sample, on `deliveryQueue`.
    private func receive(_ sample: CapturedWindowSample, generation sampleGeneration: UInt64) {
        let now = DispatchTime.now().uptimeNanoseconds
        let delivery: (WindowFrame, [@Sendable (WindowFrameEvent) -> Void])? = lock.withLock {
            guard let capture = active, capture.generation == sampleGeneration else { return nil }
            switch sample.status {
            case .idle: counts.idle += 1; return nil
            case .other: counts.incomplete += 1; return nil
            case .complete: break
            }
            guard let buffer = sample.pixelBuffer else { counts.incomplete += 1; return nil }
            let width = CVPixelBufferGetWidth(buffer)
            let height = CVPixelBufferGetHeight(buffer)
            guard let windowSize = capture.windowSize(width: width, height: height) else {
                counts.staleSize += 1
                return nil
            }
            sequence += 1
            counts.delivered += 1
            let frame = WindowFrame(
                pixelBuffer: buffer, pixelWidth: width, pixelHeight: height, windowID: capture.windowID,
                windowSize: windowSize,
                dirtyRects: Self.dirtyRects(sample.dirtyRects, width: width, height: height),
                sequence: sequence, deliveredAt: now)
            latest = frame
            return (frame, Array(subscribers.values))
        }
        guard let (frame, handlers) = delivery else { return }
        handlers.forEach { $0(.frame(frame)) }
    }

    /// The capture's dirty rects as whole pixels inside the frame; the whole
    /// frame when the capture names none.
    static func dirtyRects(_ rects: [CGRect]?, width: Int, height: Int) -> [RFBRect] {
        let whole = [RFBRect(x: 0, y: 0, width: width, height: height)]
        guard let rects, !rects.isEmpty else { return whole }
        let clipped = rects.compactMap { rect -> RFBRect? in
            guard !rect.isNull, !rect.isInfinite else { return nil }
            let integral = rect.integral
            return RFBRect(x: Int(integral.minX), y: Int(integral.minY),
                           width: Int(integral.width), height: Int(integral.height))
                .clipped(toWidth: width, height: height)
        }
        return clipped.isEmpty ? whole : clipped
    }
}
