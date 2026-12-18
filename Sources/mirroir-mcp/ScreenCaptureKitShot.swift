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
// ABOUTME: One-shot ScreenCaptureKit capture of a single window by CGWindowID, as PNG data, then a display filtered to it.
// ABOUTME: Grabs the window regardless of Space or occlusion, so capture needs no activation (no focus steal).

import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Why a window shot produced no image, so the caller falls back to the
/// `screencapture` CLI. The raw value is the name the capture summary prints.
enum WindowShotFailure: String, Sendable, CaseIterable {
    /// The window has no `CGWindowID`, so ScreenCaptureKit cannot address it.
    case noWindowID = "no_window_id"
    /// The window is not in ScreenCaptureKit's shareable content.
    case windowNotShareable = "not_shareable"
    /// ScreenCaptureKit returned an error.
    case captureError = "error"
    /// ScreenCaptureKit released its completion handler without calling it.
    /// `replayd` keys capture clients by executable path, so two live processes
    /// of the same binary (the MCP server and a `mirroir-mcp test` run) keep
    /// interrupting each other's connection; the interrupted request's handler
    /// is released unanswered (ReplayKit error 4097).
    case handlerDropped = "handler_dropped"
    /// No answer arrived within `ScreenCaptureKitShot.timeout`.
    case timedOut = "timeout"

    /// Whether the next request is likely to succeed.
    var isBrief: Bool {
        switch self {
        case .captureError, .handlerDropped: return true
        case .noWindowID, .windowNotShareable, .timedOut: return false
        }
    }
}

/// The result of one window shot.
enum WindowShotOutcome: Sendable {
    case captured(Data)
    case unavailable(WindowShotFailure)
}

/// Captures a single window by its `CGWindowID` through a `WindowImageProviding`
/// (ScreenCaptureKit in production).
///
/// `SCScreenshotManager.captureImage` (macOS 14+) reaches a window on any Space,
/// occluded or not, without bringing it forward — unlike the `screencapture` CLI,
/// which only sees the current Space and so forces an activation that steals the
/// user's focus.
///
/// The provider's completion API is bridged to the synchronous capture path
/// with a semaphore and no Swift concurrency in between. A provider that
/// releases the completion without calling it — what a `mirroir test` run hits
/// while an MCP server of the same binary is live (see `.handlerDropped`) — is
/// detected the moment the closure is released (`ReplySentinel`), so that case
/// returns at once instead of waiting out `timeout`. The timeout bounds only a provider
/// that keeps the request alive and never answers.
enum ScreenCaptureKitShot {

    /// How long to wait for a provider that holds the request but never answers.
    static let timeout: DispatchTimeInterval = .seconds(10)

    /// How many times a brief failure is tried before it counts as a failure.
    /// `replayd` refuses a request now and then (SCStream error -3811, or the
    /// released handler above) and serves the next one.
    static let briefFailureAttempts = 3

    /// The pause between attempts after a brief failure.
    static let briefFailureDelay: TimeInterval = 0.25

    /// Capture the window with `windowID`, or say why no image was produced.
    /// An error or a released handler is tried again; a window that isn't
    /// shareable, or a provider that never answered, is not.
    static func capture(
        windowID: CGWindowID,
        windowFrame: CGRect,
        provider: any WindowImageProviding = ScreenCaptureKitProvider(),
        timeout: DispatchTimeInterval = timeout,
        attempts: Int = briefFailureAttempts,
        retryDelay: TimeInterval = briefFailureDelay
    ) -> WindowShotOutcome {
        var outcome = attempt(windowID: windowID, windowFrame: windowFrame, provider: provider, timeout: timeout)
        var remaining = attempts - 1
        while remaining > 0, case .unavailable(let failure) = outcome, failure.isBrief {
            Thread.sleep(forTimeInterval: retryDelay)
            outcome = attempt(windowID: windowID, windowFrame: windowFrame, provider: provider, timeout: timeout)
            remaining -= 1
        }
        return outcome
    }

    /// One capture request, bridged from the provider's completion.
    private static func attempt(
        windowID: CGWindowID,
        windowFrame: CGRect,
        provider: any WindowImageProviding,
        timeout: DispatchTimeInterval
    ) -> WindowShotOutcome {
        let latch = ShotLatch()
        // The sentinel lives only in the closure's capture list: when the
        // provider releases the closure, the sentinel goes with it.
        provider.captureWindowImage(windowID: windowID, windowFrame: windowFrame) {
            [sentinel = ReplySentinel(latch: latch)] reply in
            sentinel.deliver(reply)
        }
        let outcome = latch.wait(timeout: timeout)
        if case .unavailable(let failure) = outcome {
            DebugLog.log("ScreenCaptureKitShot",
                "no image for window \(windowID): \(failure.rawValue)")
        }
        return outcome
    }
}

/// What looking a window up in ScreenCaptureKit's shareable content found.
///
/// `@unchecked Sendable`: `SCContentFilter`, `SCWindow` and `SCDisplay` are not
/// marked Sendable, but nothing mutates them after ScreenCaptureKit hands them
/// over; they only cross from its callback queue to the thread that starts a
/// capture with them.
enum ScreenCaptureKitWindowLookup: @unchecked Sendable {
    /// A filter capturing the window alone, wherever it is, plus the window and
    /// the displays, for the screenshot's display-filtered retry.
    case found(SCContentFilter, window: SCWindow, displays: [SCDisplay])
    /// The window is not in the shareable content (closed, or not capturable).
    case notShareable
    /// The shareable content could not be read.
    case failed(String)
}

/// Finds one window by `CGWindowID` in ScreenCaptureKit's shareable content and
/// sizes a capture of it. The one lookup the screenshot and the viewer's frame
/// stream both go through.
enum ScreenCaptureKitWindow {

    /// Look the window up and hand back a desktop-independent filter for it.
    static func lookUp(windowID: CGWindowID, reply: @escaping @Sendable (ScreenCaptureKitWindowLookup) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(
            false, onScreenWindowsOnly: false
        ) { content, error in
            guard let content else {
                reply(.failed(error.map { "\($0)" } ?? "no shareable content"))
                return
            }
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                reply(.notShareable)
                return
            }
            reply(.found(SCContentFilter(desktopIndependentWindow: window), window: window, displays: content.displays))
        }
    }

    /// The window's size in pixels: its content rect in points times the
    /// display's backing scale, so a capture is pixel for pixel.
    static func pixelSize(of filter: SCContentFilter) -> (width: Int, height: Int) {
        (Int(filter.contentRect.width * CGFloat(filter.pointPixelScale)),
         Int(filter.contentRect.height * CGFloat(filter.pointPixelScale)))
    }

    /// A configuration capturing the window at `pixelSize(of:)`, without the
    /// cursor or the window shadow.
    static func configuration(for filter: SCContentFilter) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let size = pixelSize(of: filter)
        config.width = size.width
        config.height = size.height
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return config
    }
}

/// Production `WindowImageProviding`: ScreenCaptureKit's completion-handler API.
///
/// The window's lookup is kept between captures (`ScreenCaptureKitWindowCache`),
/// which also owns the fall back to a fresh lookup when a kept one fails.
struct ScreenCaptureKitProvider: WindowImageProviding {

    private let windowCache: ScreenCaptureKitWindowCache<ScreenCaptureKitWindowLookup>

    init(windowCache: ScreenCaptureKitWindowCache<ScreenCaptureKitWindowLookup> = .init()) {
        self.windowCache = windowCache
    }

    func captureWindowImage(
        windowID: CGWindowID, windowFrame: CGRect, reply: @escaping @Sendable (WindowImageReply) -> Void
    ) {
        windowCache.capture(
            windowID: windowID, windowFrame: windowFrame,
            lookUp: { found in ScreenCaptureKitWindow.lookUp(windowID: windowID, reply: found) },
            isFound: { if case .found = $0 { return true } else { return false } },
            captureWith: Self.capture,
            reply: reply)
    }

    /// Capture the window a lookup found, retrying through its display when
    /// the single-window capture gives no image.
    private static func capture(
        _ lookup: ScreenCaptureKitWindowLookup, reply: @escaping @Sendable (WindowImageReply) -> Void
    ) {
        let filter: SCContentFilter
        let retry: DisplayRetry?
        switch lookup {
        case .found(let found, let window, let displays):
            filter = found
            retry = DisplayRetry(window: window, displays: displays)
        case .notShareable: reply(.windowNotShareable); return
        case .failed(let message): reply(.failed(message)); return
        }
        SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: ScreenCaptureKitWindow.configuration(for: filter)
        ) { image, error in
            if let image, let png = Self.png(from: image) {
                reply(.image(png))
                return
            }
            let windowFailure = error.map { "\($0)" } ?? "no image"
            guard let retry else {
                reply(.failed("window: \(windowFailure); display: no display holds the whole window"))
                return
            }
            retry.capture(windowFailure: windowFailure, reply: reply)
        }
    }

    /// Encode a `CGImage` as PNG, matching the `screencapture` output format.
    static func png(from image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

/// The second ScreenCaptureKit path, for a single-window capture that gave no
/// image, as reported on macOS 27.0.1 for the iPhone Mirroring window while
/// capturing the whole display worked (mirroir-mcp#99). The display filter
/// includes only this window, so it is composited alone and a window covering
/// it does not show through; cropped to the window's frame it is the picture
/// the single-window capture would have given.
///
/// `@unchecked Sendable`: the filter and configuration are built once in
/// `init`, never changed, and only handed to ScreenCaptureKit, which crosses
/// queues with them itself.
private struct DisplayRetry: @unchecked Sendable {
    private let windowID: CGWindowID
    private let filter: SCContentFilter
    private let config: SCStreamConfiguration

    /// nil when no display holds the whole window (see `WindowDisplayCrop`).
    init?(window: SCWindow, displays: [SCDisplay]) {
        guard let crop = WindowDisplayCrop.locate(
            windowFrame: window.frame, displayFrames: displays.map(\.frame)
        ) else { return nil }
        windowID = window.windowID
        filter = SCContentFilter(display: displays[crop.displayIndex], including: [window])
        let scale = CGFloat(filter.pointPixelScale)
        config = SCStreamConfiguration()
        config.sourceRect = crop.sourceRect
        config.width = Int(crop.sourceRect.width * scale)
        config.height = Int(crop.sourceRect.height * scale)
        config.showsCursor = false
    }

    func capture(windowFailure: String, reply: @escaping @Sendable (WindowImageReply) -> Void) {
        let windowID = windowID
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
            guard let image, let png = ScreenCaptureKitProvider.png(from: image) else {
                let displayFailure = error.map { "\($0)" } ?? "no image"
                reply(.failed("window: \(windowFailure); display: \(displayFailure)"))
                return
            }
            DebugLog.log("ScreenCaptureKitShot",
                "window \(windowID): single-window capture gave no image (\(windowFailure)), "
                + "the display capture did")
            reply(.image(png))
        }
    }
}

/// One-shot result slot the capturing thread waits on. The first resolution
/// wins; later ones (a reply after a timeout, the sentinel after a reply) are
/// ignored.
private final class ShotLatch: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var outcome: WindowShotOutcome?

    func resolve(_ value: WindowShotOutcome) {
        let first: Bool = lock.withLock {
            guard outcome == nil else { return false }
            outcome = value
            return true
        }
        if first { semaphore.signal() }
    }

    func wait(timeout: DispatchTimeInterval) -> WindowShotOutcome {
        _ = semaphore.wait(timeout: .now() + timeout)
        return lock.withLock {
            if let outcome { return outcome }
            outcome = .unavailable(.timedOut)
            return .unavailable(.timedOut)
        }
    }
}

/// Rides inside the reply closure handed to the provider. Delivering a reply
/// resolves the latch; being deallocated without one means the provider
/// released the closure unanswered, which resolves it as `.handlerDropped`.
private final class ReplySentinel: @unchecked Sendable {
    private let latch: ShotLatch

    init(latch: ShotLatch) {
        self.latch = latch
    }

    func deliver(_ reply: WindowImageReply) {
        switch reply {
        case .image(let data): latch.resolve(.captured(data))
        case .windowNotShareable: latch.resolve(.unavailable(.windowNotShareable))
        case .failed(let message):
            DebugLog.log("ScreenCaptureKitShot", "capture failed: \(message)")
            latch.resolve(.unavailable(.captureError))
        }
    }

    deinit {
        latch.resolve(.unavailable(.handlerDropped))
    }
}
