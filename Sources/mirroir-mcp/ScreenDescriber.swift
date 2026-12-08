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
// ABOUTME: Orchestrates screenshot capture, text recognition, and tap-point computation.
// ABOUTME: Delegates raw OCR to a pluggable TextRecognizing backend for the describe_screen tool.

import CoreGraphics
import Foundation
import HelperLib
import ImageIO

/// Runs OCR on the iPhone Mirroring window screenshot and returns detected
/// text elements with their tap coordinates in the mirroring window's point space.
final class ScreenDescriber: Sendable {
    private let bridge: any WindowBridging
    private let capture: any ScreenCapturing
    private let textRecognizer: any TextRecognizing
    private let isMobile: Bool

    init(
        bridge: any WindowBridging,
        capture: any ScreenCapturing,
        textRecognizer: any TextRecognizing = AppleVisionTextRecognizer(),
        isMobile: Bool = true
    ) {
        self.bridge = bridge
        self.capture = capture
        self.textRecognizer = textRecognizer
        self.isMobile = isMobile
    }

    /// Result of a describe operation: detected elements, unlabeled icons, navigation hints,
    /// plus the screenshot and OCR timing.
    struct DescribeResult: Sendable {
        let elements: [TapPoint]
        let icons: [IconDetector.DetectedIcon]
        let hints: [String]
        let screenshotBase64: String
        /// Time spent in OCR text recognition, in milliseconds.
        let ocrTimeMs: Int
        /// Why text recognition failed, when it did. Nil means the engine ran:
        /// an empty `elements` list then genuinely means no text on screen.
        let ocrFailure: String?
        /// Token counts the vision model reported for this frame. Nil for the
        /// OCR describer, and for vision providers that do not report usage.
        let visionUsage: ChatCompletionUsage?
        /// The described frame was a uniform fill (rotation, launch, scene swap):
        /// `elements` is empty because the screen is transitioning, not because
        /// it holds no text. The vision describer makes no model call for it.
        let screenBlank: Bool
        /// Why the target's accessibility tree could not be read, on a target
        /// that has one. Nil when it was read, and on targets with none.
        var treeFailure: String?
        /// The accessibility tree was larger than the read limit, so some of
        /// its text may be missing.
        var treeTruncated = false
        /// The Vision read that produced `elements`: its level, and why it was
        /// made in a fresh process. Nil when no Vision read ran.
        var textReading: VisionReadReport.Reading?

        /// A sentence for a failure that lists `elements`, when they came from
        /// the fast fallback: why, and what that does to them. Empty otherwise.
        var fallbackNote: String {
            textReading?.fallback.map {
                " The screen was read at the fast level (\($0)), which garbles small text and reads "
                    + "only English, French, German, Italian, Spanish and Portuguese; retry in a minute."
            } ?? ""
        }

        /// Why `elements` are not fit for a safety check, or nil when they are:
        /// the read failed, or it fell back to the fast level, which garbles
        /// small labels ("alendrier" for "Calendrier", measured 2026-12-07) and
        /// reads only six languages.
        var unfitForSafetyCheck: String? {
            if let ocrFailure { return ocrFailure }
            return textReading?.fallback.map { "it was read only at the fast level: \($0)" }
        }

        init(elements: [TapPoint], icons: [IconDetector.DetectedIcon] = [],
             hints: [String] = [], screenshotBase64: String, ocrTimeMs: Int = 0,
             ocrFailure: String? = nil, visionUsage: ChatCompletionUsage? = nil,
             screenBlank: Bool = false) {
            self.elements = elements
            self.icons = icons
            self.hints = hints
            self.screenshotBase64 = screenshotBase64
            self.ocrTimeMs = ocrTimeMs
            self.ocrFailure = ocrFailure
            self.visionUsage = visionUsage
            self.screenBlank = screenBlank
        }

        /// This result with `elements` in place of its own, and what reading
        /// the accessibility tree came to.
        func withTree(elements: [TapPoint], failure: String?, truncated: Bool) -> DescribeResult {
            var copy = DescribeResult(
                elements: elements, icons: icons, hints: hints, screenshotBase64: screenshotBase64,
                ocrTimeMs: ocrTimeMs, ocrFailure: ocrFailure, visionUsage: visionUsage,
                screenBlank: screenBlank)
            copy.treeFailure = failure
            copy.treeTruncated = truncated
            copy.textReading = textReading
            return copy
        }
    }

    /// Capture the mirroring window, run OCR, and return detected text elements
    /// with their tap coordinates plus the screenshot as base64 PNG.
    ///
    /// Nil `settleTimeoutUs` describes the first frame: local OCR is cheap and
    /// its callers poll with their own retry delays, so waiting for a settled
    /// frame would only add latency (the full settle window on an animated screen).
    func describe(settleTimeoutUs: UInt32?) -> DescribeResult? {
        guard let frame = captureFrame(settleTimeoutUs: settleTimeoutUs ?? 0) else {
            return nil
        }
        return describe(frame: frame)
    }

    /// A clean capture of the window (no grid overlay), for reads of part of it.
    func captureFrame(settleTimeoutUs: UInt32) -> CaptureResult? {
        capture.captureSettledWithInfo(timeoutUs: settleTimeoutUs)
    }

    /// The text recognizer this describer reads with.
    var recognizer: any TextRecognizing { textRecognizer }

    /// Run OCR and icon detection on an already captured `frame`.
    func describe(frame: CaptureResult) -> DescribeResult? {
        let info = frame.info
        let data = frame.data
        WindowSizeLedger.record(target: bridge.targetName, size: info.size)

        // Create CGImage for text recognition (OCR runs on the clean image, before grid overlay)
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
        else { return nil }

        // Upscale small screenshots so Apple Vision can resolve text on
        // narrow zoom modes (e.g. "Smaller" at ~424px). The coordinate math
        // in recognizers self-corrects because backingScale is derived from
        // the image/window ratio.
        let ocrImage = ImageUpscaler.upscaleIfNeeded(
            image: cgImage, minWidth: EnvConfig.ocrMinImageWidth
        )

        let windowWidth = Double(info.size.width)
        let windowHeight = Double(info.size.height)

        // Detect the iOS content area and delegate text recognition to the
        // pluggable backend. The recognizer returns elements in window-point space.
        let contentBounds = ContentBoundsDetector.detect(image: ocrImage)
        let ocrStart = CFAbsoluteTimeGetCurrent()
        // A recognition failure is reported, not folded into an empty result:
        // the rest of the description (screenshot, icons, hints) is still worth
        // returning, but the caller has to be told the text layer is missing
        // rather than empty.
        var rawElements: [RawTextElement] = []
        var ocrFailure: String?
        let readingBefore = VisionReadReport.shared.latest
        do {
            rawElements = try textRecognizer.recognizeText(
                in: ocrImage, windowSize: info.size, contentBounds: contentBounds
            )
        } catch {
            ocrFailure = String(describing: error)
            DebugLog.persist("OCR", "text recognition failed: \(ocrFailure ?? "")")
        }
        let ocrMs = Int((CFAbsoluteTimeGetCurrent() - ocrStart) * 1000)
        let textReading = VisionReadReport.shared.reading(after: readingBefore)
        DebugLog.log("OCR", "level=\(textReading?.level.rawValue ?? EnvConfig.ocrRecognitionLevel) "
            + "elements=\(rawElements.count) time=\(ocrMs)ms")

        // Apply smart tap-point offsets: short labels are shifted upward
        // toward the icon/button above them.
        let elements = TapPointCalculator.computeTapPoints(
            elements: rawElements, windowWidth: windowWidth, windowHeight: windowHeight
        )

        // Detect unlabeled icons in OCR-empty zones (tab bars, toolbars)
        let icons = IconDetector.detect(
            image: ocrImage, ocrElements: elements, windowSize: info.size
        )

        // Detect navigation patterns and generate target-appropriate hints.
        // Detected icon positions feed tab-bar detection so icon-only tab
        // bars (no OCR text) still produce a tab-bar hint.
        let iconPoints = icons.map {
            TapPoint(text: "", tapX: $0.tapX, tapY: $0.tapY, confidence: 1.0)
        }
        let hints = NavigationHintDetector.detect(
            elements: elements, iconPoints: iconPoints,
            windowHeight: windowHeight, isMobile: isMobile
        )

        // Local OCR is cheap, so it always runs; the blank flag only explains
        // an empty result, matching what the vision describer reports.
        let screenBlank = elements.isEmpty && icons.isEmpty && ocrFailure == nil
            && BlankFrameDetector.isBlank(cgImage)

        let griddedData = GridOverlay.addOverlay(to: data, windowSize: info.size) ?? data
        let base64 = griddedData.base64EncodedString()

        var result = DescribeResult(elements: elements, icons: icons, hints: hints,
                                    screenshotBase64: base64, ocrTimeMs: ocrMs,
                                    ocrFailure: ocrFailure, screenBlank: screenBlank)
        result.textReading = textReading
        return result
    }

}
