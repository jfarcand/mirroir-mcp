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
// ABOUTME: System-boundary protocols for what the target shows and plays: screenshot capture, window images, the live
// ABOUTME: frame stream and its video encoder, recording, an app's audio, speech-to-text, text recognition, describers, the status bar.

import AppKit
import CoreGraphics
import CoreVideo
import Foundation
import HelperLib

/// Bundled capture output: screenshot data + the window info used to capture it.
/// Eliminates redundant getWindowInfo() calls when the caller needs both.
struct CaptureResult: Sendable {
    let data: Data
    let info: WindowInfo
}

/// Abstracts screenshot capture from the mirroring window.
protocol ScreenCapturing: Sendable {
    /// Capture the target window returning screenshot data + window info in one call.
    /// Single source of truth — eliminates duplicate getWindowInfo() calls.
    func captureWithInfo() -> CaptureResult?
    /// Capture the target window and return raw PNG data.
    func captureData() -> Data?
    /// Capture the target window and return base64-encoded PNG.
    func captureBase64() -> String?
}

/// The answer to one window-image request.
enum WindowImageReply: Sendable {
    /// The window's pixels, PNG-encoded.
    case image(Data)
    /// The window is not in the shareable content (closed, or not capturable).
    case windowNotShareable
    /// The capture API reported an error (no Screen Recording permission, a
    /// window that cannot start a stream, ...).
    case failed(String)
}

/// Abstracts asynchronous capture of a single window's pixels by `CGWindowID`
/// (ScreenCaptureKit in production).
///
/// `reply` is called at most once. A provider that drops `reply` without
/// calling it is a failure the caller detects the moment the closure is
/// released, so it must not keep it alive past the request.
///
/// `windowFrame` is the window's frame in points as the caller last read it: a
/// provider that keeps what it learned about a window between requests uses it
/// to tell that the window was moved, rotated or resized.
protocol WindowImageProviding: Sendable {
    func captureWindowImage(
        windowID: CGWindowID, windowFrame: CGRect, reply: @escaping @Sendable (WindowImageReply) -> Void)
}

/// Where a window frame stream stands, as its subscribers are told.
enum WindowStreamState: Equatable, Sendable {
    /// No subscriber, so no stream.
    case stopped
    /// A subscriber arrived and the stream is opening.
    case starting
    /// Frames of the window arrive at this pixel size.
    case streaming(windowID: CGWindowID, pixelWidth: Int, pixelHeight: Int)
    /// The target has no window (closed, minimized, the app not running);
    /// the stream opens again when one appears.
    case noWindow
    /// The stream failed and is retried after a backoff.
    case failed(WindowStreamFailure)
}

/// Why a window frame stream is not delivering frames.
enum WindowStreamFailure: Equatable, Sendable {
    /// The window is not in ScreenCaptureKit's shareable content.
    case notShareable
    /// ScreenCaptureKit refused to start the stream, after the brief-failure retries.
    case startRefused(String)
    /// A running stream stopped with this error.
    case stoppedWithError(String)
}

/// What a frame stream subscriber receives, in order, on the stream's delivery queue.
enum WindowFrameEvent: Sendable {
    /// A complete frame with new pixels.
    case frame(WindowFrame)
    /// The stream's state changed.
    case state(WindowStreamState)
}

/// A subscriber's handle, given back to unsubscribe.
struct WindowFrameSubscription: Hashable, Sendable {
    let id: UInt64
}

/// A live stream of the target window's frames, shared by every subscriber
/// (ScreenCaptureKit in production). The stream runs while at least one
/// subscriber is registered: the first one starts it, the last one leaving
/// stops it. Events reach subscribers on one dedicated serial queue, never the
/// main thread or the tool loop, so a handler must not block it for long.
protocol WindowFrameStreaming: AnyObject, Sendable {
    /// Register `handler`. It first receives the current state and, when the
    /// stream has one, the latest frame (a full refresh), then every event.
    func subscribe(_ handler: @escaping @Sendable (WindowFrameEvent) -> Void) -> WindowFrameSubscription
    /// Remove a subscriber. No event reaches it once this returns, except one
    /// its handler is already running.
    func unsubscribe(_ subscription: WindowFrameSubscription)
    /// The newest complete frame, for a full refresh; nil when not streaming.
    var latestFrame: WindowFrame? { get }
    /// The current state.
    var state: WindowStreamState { get }
}

/// What one capture callback carried, before the stream turns it into a frame.
struct CapturedWindowSample: @unchecked Sendable {
    /// What the capture says of this sample.
    enum Status: Sendable, Equatable {
        /// New pixels.
        case complete
        /// Nothing changed since the previous frame.
        case idle
        /// Blank, suspended, started, stopped: no usable pixels.
        case other
    }
    let status: Status
    /// The pixels (BGRA, sRGB); nil when the sample carries none. Never
    /// written after delivery, which is why the sample may cross queues.
    let pixelBuffer: CVPixelBuffer?
    /// The changed regions, in frame pixels; nil when the capture names none.
    let dirtyRects: [CGRect]?
}

/// Callbacks a capture session reports through, on the queue it was opened with.
struct WindowCaptureCallbacks: Sendable {
    /// One sample of the window.
    let sample: @Sendable (CapturedWindowSample) -> Void
    /// The session stopped by itself, with this error.
    let stopped: @Sendable (String) -> Void
}

/// The answer to opening or resizing a capture session.
enum WindowCaptureOpening: Sendable {
    /// The session runs and delivers frames of this pixel size.
    case running(pixelWidth: Int, pixelHeight: Int)
    /// The window is not in the shareable content.
    case notShareable
    /// The capture API refused; `isBrief` when the next try is likely to work
    /// (SCStream error -3811, "Failed to start stream").
    case failed(String, isBrief: Bool)
}

/// One open video capture of one window (an `SCStream` in production).
protocol WindowCaptureSession: AnyObject, Sendable {
    /// Follow a new size of the same window. Blocks until the capture answers.
    func resize() -> WindowCaptureOpening
    /// Stop the capture. Blocks until it has stopped; no callback follows.
    func stop()
}

/// Opens video captures of a window: the ScreenCaptureKit boundary under
/// `WindowFrameStream`.
protocol WindowCaptureSessionOpening: Sendable {
    /// Open a capture of `windowID` at most `maxFps` frames per second,
    /// reporting through `callbacks` on `queue`. Blocks until the capture
    /// started or failed; `session` is nil unless the answer is `.running`.
    func open(windowID: CGWindowID, maxFps: Int, queue: DispatchQueue,
              callbacks: WindowCaptureCallbacks) -> (session: (any WindowCaptureSession)?, answer: WindowCaptureOpening)
}

/// One encoded video frame, Annex-B, ready for an Open H.264 rectangle.
struct EncodedVideoFrame: Equatable, Sendable {
    /// The `WindowFrame.sequence` it encodes.
    let sequence: UInt64
    /// The window it shows.
    let windowID: CGWindowID
    /// Start-code-delimited NAL units; a keyframe starts with SPS and PPS.
    let annexB: [UInt8]
    /// An IDR frame a decoder can start from.
    let isKeyframe: Bool
    /// The first frame of a new encoder session (start, or a size change):
    /// a decoder must drop its context before this frame.
    let startsNewContext: Bool
    /// The frame size in pixels.
    let pixelWidth: Int
    let pixelHeight: Int
    /// Seconds from handing the frame to the encoder to this output.
    let encodeSeconds: Double
}

/// Why an encoder produced no frame.
enum VideoEncodingError: Error, Equatable, Sendable {
    /// The compression session could not be created at this size.
    case sessionCreationFailed(status: Int32, width: Int, height: Int)
    /// The encoder refused or failed one frame.
    case encodeFailed(status: Int32)
    /// The encoder's output could not be turned into Annex-B.
    case malformedOutput(String)
}

/// Encodes window frames into a video stream (VideoToolbox H.264 in
/// production). Output arrives asynchronously, in frame order, on the
/// encoder's own serial queue.
protocol VideoFrameEncoding: AnyObject, Sendable {
    /// Encode one frame. A frame of another size than the previous one
    /// starts a new session, whose first frame is a keyframe.
    func encode(_ frame: WindowFrame)
    /// Make the next encoded frame a keyframe (a new client, a refresh request).
    func requestKeyframe()
    /// Tear the session down; no output follows once frames in flight are done.
    func invalidate()
}

/// What stopping a recording produced.
struct RecordingStop: Equatable, Sendable {
    /// The saved video, when there is one.
    let filePath: String?
    /// Why no video can be returned.
    let error: String?
    /// Set when the recorder had already stopped on its own before it was
    /// asked to: what ended it. The file holds the video up to that point.
    var endedEarly: String? = nil
}

/// Abstracts video recording of the mirroring window.
protocol ScreenRecording: Sendable {
    /// Whether a recording is running now.
    var isRecording: Bool { get }
    func startRecording(fileName: String?, maxSeconds: Int) -> String?
    func stopRecording() -> RecordingStop
}

/// What one audio capture of an app produced.
enum AudioCaptureReply: Sendable, Equatable {
    /// The app's audio was written to the file; `peak` is the loudest sample
    /// (0 to about 1), so a silent capture can be told from a quiet one,
    /// `seconds` how much was recorded and `end` why the recording stopped.
    case recorded(peak: Float, seconds: Double, end: RecordingEnd)
    /// The app is not in the shareable content (not running, or not capturable).
    case appNotShareable
    /// The capture API reported an error (no Screen Recording grant, ...).
    case failed(String)
}

/// Abstracts capture of the sound one app plays (ScreenCaptureKit in
/// production): only that app's audio, whatever else the Mac plays, and
/// whether or not the Mac's output is muted.
protocol AppAudioCapturing: Sendable {
    /// Record up to `seconds` of the audio of the app with process `pid` into
    /// `file`, stopping earlier when `stopRule` says what plays is silent or over.
    func captureAudio(pid: pid_t, seconds: Double, stopRule: ListenStopRule, to file: URL) -> AudioCaptureReply
}

/// What one transcription produced.
enum TranscriptionReply: Sendable, Equatable {
    /// The words heard, in order (empty when nothing was said), the language
    /// they were read in and the on-device engine that read them.
    case text(String, language: String, engine: String)
    /// No on-device model exists for the language asked.
    case unsupportedLanguage(String)
    /// This macOS has no on-device transcriber.
    case unavailable(String)
    /// The transcriber failed.
    case failed(String)
}

/// Abstracts speech-to-text that runs on the Mac (SpeechAnalyzer in
/// production): the audio never leaves the machine.
protocol SpeechTranscribing: Sendable {
    /// Transcribe the speech in `file`, spoken in `language` (BCP-47, e.g. "fr-CA").
    func transcribe(file: URL, language: String) -> TranscriptionReply
}

/// Abstracts raw text recognition from a screenshot image.
/// Implementations produce `[RawTextElement]` in window-point space,
/// decoupling the OCR engine from the rest of the describe pipeline.
protocol TextRecognizing: Sendable {
    /// Recognize text elements in a screenshot.
    ///
    /// - Parameters:
    ///   - image: The raw screenshot as a `CGImage`.
    ///   - windowSize: Size of the target window in points (for coordinate scaling).
    ///   - contentBounds: Pixel-space rect from `ContentBoundsDetector`
    ///     (caller computes this before invoking).
    /// - Returns: Text elements with coordinates in window-point space. An empty
    ///   array means the image held no text.
    /// - Throws: `TextRecognitionError` when the engine itself failed, which is
    ///   a different answer from "no text" and must reach the caller as one.
    func recognizeText(
        in image: CGImage,
        windowSize: CGSize,
        contentBounds: CGRect
    ) throws -> [RawTextElement]
}

/// A text recognition engine failed to produce an answer.
///
/// Distinct from recognizing nothing: a blank screen legitimately yields zero
/// elements, while these cases mean the pipeline is broken and the caller is
/// looking at an absence of information rather than information about absence.
enum TextRecognitionError: Error, CustomStringConvertible {
    /// The Vision request failed, including after retry and CPU fallback.
    case visionRequestFailed(underlying: any Error)
    /// A backend inside a composite failed; the others may have succeeded.
    case backendFailed(name: String, underlying: any Error)
    /// The read in this process did not answer in time, or could not start
    /// behind one that had not, and the fresh-process read failed too.
    case unanswered(reason: String)

    var description: String {
        switch self {
        case .visionRequestFailed(let underlying):
            return "Vision text recognition failed: \(underlying)"
        case .backendFailed(let name, let underlying):
            return "\(name) failed: \(underlying)"
        case .unanswered(let reason):
            return "Vision text recognition did not answer: \(reason)"
        }
    }
}

/// Abstracts OCR-based screen element detection.
protocol ScreenDescribing: Sendable {
    /// Describe the current screen.
    ///
    /// - Parameter settleTimeoutUs: How long to wait for two consecutive
    ///   identical frames before describing (0 describes the first frame).
    ///   Nil uses the describer's own policy: the vision describer settles,
    ///   because a transitional frame still bills a full model call; the local
    ///   OCR describer does not, because its callers poll with their own delays
    ///   and a stale frame only costs one more cheap describe.
    func describe(settleTimeoutUs: UInt32?) -> ScreenDescriber.DescribeResult?

    /// Describe the full page by scrolling through all viewports.
    /// Delegates to `CalibrationScroller.collectFullPage()` for element collection.
    ///
    /// - Parameters:
    ///   - input: Input provider for scroll gestures.
    ///   - bridge: Window bridge for getting window dimensions.
    ///   - maxScrolls: Maximum number of scroll attempts.
    ///   - anchor: The point to scroll at, for a list inside the screen; nil scrolls the page.
    /// - Returns: The scroll result with all unique elements, or nil if OCR failed.
    func describeFullPage(
        input: any InputProviding,
        bridge: any WindowBridging,
        maxScrolls: Int,
        anchor: CGPoint?
    ) -> CalibrationScroller.ScrollResult?
}

extension ScreenDescribing {
    /// Describe the current screen with the describer's own settle policy.
    func describe() -> ScreenDescriber.DescribeResult? {
        describe(settleTimeoutUs: nil)
    }

    func describeFullPage(
        input: any InputProviding,
        bridge: any WindowBridging,
        maxScrolls: Int = EnvConfig.defaultScrollMaxAttempts,
        anchor: CGPoint? = nil
    ) -> CalibrationScroller.ScrollResult? {
        CalibrationScroller.collectFullPage(
            describer: self, input: input,
            bridge: bridge, maxScrolls: maxScrolls, anchor: anchor
        )
    }
}

// MARK: - Conformances

extension ScreenCapture: ScreenCapturing {}

extension ScreenRecorder: ScreenRecording {}

extension ScreenCaptureKitAudio: AppAudioCapturing {}

extension OnDeviceTranscriber: SpeechTranscribing {}

extension AppleVisionTextRecognizer: TextRecognizing {}

extension CoreMLElementDetector: TextRecognizing {}

extension CompositeTextRecognizer: TextRecognizing {}

extension ScreenDescriber: ScreenDescribing {}

extension VisionScreenDescriber: ScreenDescribing {}

/// A describer that can read the status bar on its own, enlarged.
protocol StatusBarReading: Sendable {
    /// The text in the top `zoneFraction` of a fresh frame, read at `scale` times its size,
    /// in window points. Nil when the frame could not be captured or read.
    func readStatusBarEnlarged(zoneFraction: Double, scale: Int) -> [TapPoint]?
}
