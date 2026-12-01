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
// ABOUTME: The ScreenCaptureKit side of the viewer's frame stream: an SCStream of one window in BGRA sRGB at pixel size.
// ABOUTME: Bridges SCStream's async start, resize and stop to blocking calls, and reports each sample's status and dirty rects.

import CoreMedia
import CoreVideo
import Foundation
import HelperLib
import ScreenCaptureKit

/// Production `WindowCaptureSessionOpening`.
struct ScreenCaptureKitFrameSessionOpener: WindowCaptureSessionOpening {

    /// Frames ScreenCaptureKit may hold for the stream.
    var queueDepth: Int = TimingConstants.viewerStreamQueueDepth

    func open(windowID: CGWindowID, maxFps: Int, queue: DispatchQueue,
              callbacks: WindowCaptureCallbacks) -> (session: (any WindowCaptureSession)?, answer: WindowCaptureOpening) {
        guard case .found(let filter, _, _) = ScreenCaptureKitFrameSession.lookUp(windowID: windowID) else {
            return (nil, .notShareable)
        }
        let config = ScreenCaptureKitWindow.configuration(for: filter)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(maxFps, 1)))
        config.queueDepth = queueDepth
        let session = ScreenCaptureKitFrameSession(windowID: windowID, filter: filter,
                                                   config: config, callbacks: callbacks)
        let answer = session.start(queue: queue)
        guard case .running = answer else { return (nil, answer) }
        return (session, answer)
    }
}

/// One `SCStream` of one window. Its output and delegate are this object; the
/// stream calls them on the queue the session was opened with.
final class ScreenCaptureKitFrameSession: NSObject, WindowCaptureSession, SCStreamOutput, SCStreamDelegate,
                                          @unchecked Sendable {
    // @unchecked Sendable: `stream` and `config` are set in `start` and read in
    // `resize` and `stop`, all called from the frame stream's control queue
    // only; the ScreenCaptureKit callbacks read only the immutable `callbacks`
    // and the lock-guarded `isStopping`.

    private let windowID: CGWindowID
    private let filter: SCContentFilter
    private let config: SCStreamConfiguration
    private let callbacks: WindowCaptureCallbacks
    private var stream: SCStream?
    private let stoppingLock = NSLock()
    private var isStopping = false

    /// The error code ScreenCaptureKit gives a stream `replayd` refused to
    /// start ("Failed to start stream"); the next try usually works.
    static let startRefusedCode = -3811

    init(windowID: CGWindowID, filter: SCContentFilter, config: SCStreamConfiguration,
         callbacks: WindowCaptureCallbacks) {
        self.windowID = windowID
        self.filter = filter
        self.config = config
        self.callbacks = callbacks
    }

    /// The shared window lookup, waited for.
    static func lookUp(windowID: CGWindowID) -> ScreenCaptureKitWindowLookup {
        let box = Blocking<ScreenCaptureKitWindowLookup>()
        ScreenCaptureKitWindow.lookUp(windowID: windowID) { box.resolve($0) }
        return box.wait(timeout: ScreenCaptureKitShot.timeout) ?? .failed("shareable content timed out")
    }

    fileprivate func start(queue: DispatchQueue) -> WindowCaptureOpening {
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        } catch {
            return .failed("\(error)", isBrief: false)
        }
        let box = Blocking<Error?>()
        stream.startCapture { box.resolve($0) }
        guard let outcome = box.wait(timeout: ScreenCaptureKitShot.timeout) else {
            // A start that answers after this would leave a stream nobody stops.
            stoppingLock.withLock { isStopping = true }
            stream.stopCapture { _ in }
            return .failed("the stream did not start in time", isBrief: true)
        }
        if let error = outcome {
            return .failed("\(error)", isBrief: (error as NSError).code == Self.startRefusedCode)
        }
        self.stream = stream
        return .running(pixelWidth: config.width, pixelHeight: config.height)
    }

    func resize() -> WindowCaptureOpening {
        guard let stream else { return .failed("the stream is not running", isBrief: false) }
        guard case .found(let fresh, _, _) = Self.lookUp(windowID: windowID) else { return .notShareable }
        let size = ScreenCaptureKitWindow.pixelSize(of: fresh)
        config.width = size.width
        config.height = size.height
        let box = Blocking<Error?>()
        stream.updateConfiguration(config) { box.resolve($0) }
        guard let outcome = box.wait(timeout: ScreenCaptureKitShot.timeout) else {
            return .failed("the stream did not resize in time", isBrief: true)
        }
        if let error = outcome { return .failed("\(error)", isBrief: false) }
        return .running(pixelWidth: size.width, pixelHeight: size.height)
    }

    func stop() {
        stoppingLock.withLock { isStopping = true }
        guard let stream else { return }
        self.stream = nil
        let box = Blocking<Error?>()
        stream.stopCapture { box.resolve($0) }
        _ = box.wait(timeout: ScreenCaptureKitShot.timeout)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !stoppingLock.withLock({ isStopping }) else { return }
        callbacks.sample(Self.sample(from: sampleBuffer))
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        guard !stoppingLock.withLock({ isStopping }) else { return }
        callbacks.stopped("\(error)")
    }

    /// The status, pixels and dirty rects one sample buffer carries.
    static func sample(from sampleBuffer: CMSampleBuffer) -> CapturedWindowSample {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let raw = info[.status] as? Int,
              let frameStatus = SCFrameStatus(rawValue: raw) else {
            return CapturedWindowSample(status: .other, pixelBuffer: nil, dirtyRects: nil)
        }
        let status: CapturedWindowSample.Status
        switch frameStatus {
        case .complete: status = .complete
        case .idle: status = .idle
        default: status = .other
        }
        let dirty = (info[.dirtyRects] as? [NSDictionary])?.compactMap { CGRect(dictionaryRepresentation: $0) }
        return CapturedWindowSample(status: status, pixelBuffer: sampleBuffer.imageBuffer, dirtyRects: dirty)
    }
}

/// A one-shot value a completion handler hands to a waiting thread.
private final class Blocking<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var value: Value?

    func resolve(_ newValue: Value) {
        let first: Bool = lock.withLock {
            guard value == nil else { return false }
            value = newValue
            return true
        }
        if first { semaphore.signal() }
    }

    func wait(timeout: DispatchTimeInterval) -> Value? {
        _ = semaphore.wait(timeout: .now() + timeout)
        return lock.withLock { value }
    }
}
