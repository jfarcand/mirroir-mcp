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
// ABOUTME: Reads the status-bar strip of a frame enlarged, for scroll_to_top when a whole-screen read missed the clock.
// ABOUTME: Crops the clean capture (no grid overlay), scales it up, and maps what OCR reads back to window points.

import CoreGraphics
import Foundation
import HelperLib
import ImageIO

/// A describer that can read the status bar on its own, enlarged.
protocol StatusBarReading: Sendable {
    /// The text in the top `zoneFraction` of a fresh frame, read at `scale` times its size,
    /// in window points. Nil when the frame could not be captured or read.
    func readStatusBarEnlarged(zoneFraction: Double, scale: Int) -> [TapPoint]?
}

enum StatusBarReader {
    /// How much the strip is enlarged: small status-bar text over a busy picture
    /// is read on more pixels than the whole-screen pass gives it.
    static let scale = 3

    /// Read the top `zoneFraction` of `image` (a capture of a window `windowSize`
    /// points large) at `scale` times its size.
    ///
    /// Each line's point is the middle of its text box, not the tap point the
    /// whole-screen read computes: that one moves short labels up toward an icon
    /// above them, and above the status bar there is no phone, only the Mac.
    static func read(image: CGImage, windowSize: CGSize, zoneFraction: Double, scale: Int,
                     recognizer: any TextRecognizing) throws -> [TapPoint] {
        let stripHeight = Int((Double(image.height) * zoneFraction).rounded(.up))
        guard stripHeight > 0, scale >= 1, windowSize.width > 0,
              let strip = image.cropping(to: CGRect(x: 0, y: 0, width: image.width,
                                                    height: min(stripHeight, image.height)))
        else { return [] }
        let enlarged = ImageUpscaler.upscaleIfNeeded(image: strip, minWidth: strip.width * scale)

        // The whole frame's mapping, for the content scaling of the Larger display mode.
        let frame = WindowPointMapping(
            imageWidth: image.width, imageHeight: image.height, windowSize: windowSize,
            contentBounds: ContentBoundsDetector.detect(image: image))
        // The strip spans the window's width, so the recognizer maps it to points
        // unscaled; the frame's scale is applied after.
        let stripPoints = Double(strip.height) * Double(windowSize.width) / Double(image.width)
        let lines = try recognizer.recognizeText(
            in: enlarged, windowSize: CGSize(width: windowSize.width, height: stripPoints),
            contentBounds: CGRect(x: 0, y: 0, width: enlarged.width, height: enlarged.height))
        return lines.map { line in
            TapPoint(text: line.text, tapX: line.tapX * frame.xScale,
                     tapY: (line.textTopY + line.textBottomY) / 2 * frame.yScale,
                     confidence: line.confidence)
        }
    }
}

extension ScreenDescriber: StatusBarReading {
    func readStatusBarEnlarged(zoneFraction: Double, scale: Int) -> [TapPoint]? {
        guard let frame = captureFrame(settleTimeoutUs: 0),
              let source = CGImageSourceCreateWithData(frame.data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        do {
            return try StatusBarReader.read(image: image, windowSize: frame.info.size,
                                            zoneFraction: zoneFraction, scale: scale,
                                            recognizer: recognizer)
        } catch {
            DebugLog.persist("OCR", "status-bar read failed: \(error)")
            return nil
        }
    }
}
