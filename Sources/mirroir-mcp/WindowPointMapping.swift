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
// ABOUTME: Maps a Vision normalized bounding box on a captured frame to window points.
// ABOUTME: Shared by OCR and the icon detector, so text and icons land in the same place.

import CoreGraphics
import Foundation
import HelperLib

/// The transform from a Vision bounding box (normalized, origin bottom-left) on a
/// captured frame to window points (origin top-left).
struct WindowPointMapping {
    let windowWidth: Double
    let windowHeight: Double
    /// The frame's height in points. It may exceed the window's when the capture
    /// includes chrome (rounded corners, home indicator) past the AX-reported size.
    let imagePointHeight: Double
    let xScale: Double
    let yScale: Double
    /// True when the content sits inside dark borders on both axes (Larger display mode).
    let bordersDetected: Bool
    /// Frame pixels per window point.
    let backingScale: Double

    /// Largest relative difference between the X and Y content-to-window scales
    /// that still counts as display-mode borders. Larger mode shrinks the iOS
    /// content uniformly, so both axes scale alike; a dark screen whose content
    /// simply ends early narrows the bounds unevenly (×1.27 by ×1.77 on a
    /// WhatsApp search screen) and must not be scaled.
    static let borderScaleTolerance = 0.05

    /// Smallest dark band, as a fraction of the frame on each axis, that counts
    /// as display-mode borders rather than rounded corners or the home indicator:
    /// measured past the content's far edge, less any band before its near edge.
    static let borderMarginFraction = 0.05

    init(imageWidth: Int, imageHeight: Int, windowSize: CGSize, contentBounds: CGRect) {
        windowWidth = Double(windowSize.width)
        windowHeight = Double(windowSize.height)

        // The display backing scale is uniform (same for X and Y on macOS).
        // Derive it from the X dimension, which is reliable — screencapture
        // does not add extra horizontal content beyond the window bounds.
        let backingScale = max(Double(imageWidth) / max(windowWidth, 1.0), .ulpOfOne)
        self.backingScale = backingScale
        imagePointHeight = Double(imageHeight) / backingScale

        // Content-to-window scaling: only applied when ContentBoundsDetector
        // found SIGNIFICANT dark borders (Larger display mode). Small
        // differences (< 5% per axis) are ignored — they come from the
        // phone's rounded corners and home indicator, not from display mode
        // borders. In Larger mode the content is typically 10-20% smaller.
        // A dark app can narrow the bounds on one axis or on both; Larger mode
        // borders keep the content's aspect, so the two scales must agree.
        // Larger mode draws the content from the window's top-left corner, so its
        // borders lie past the content's right and bottom edges. A band as wide
        // before the content as after it is the window's own bezel, which a
        // zoomed-out window makes past the margin (532x1176 px frame of a 268x593
        // pt window, 2026-12-05: content from x 16 to 515), and is not scaled.
        let widthMargin = Double(imageWidth) * Self.borderMarginFraction
        let heightMargin = Double(imageHeight) * Self.borderMarginFraction
        let trailingWidth = Double(imageWidth) - Double(contentBounds.maxX)
        let trailingHeight = Double(imageHeight) - Double(contentBounds.maxY)
        let narrowedBothAxes = trailingWidth - Double(contentBounds.minX) > widthMargin
            && trailingHeight - Double(contentBounds.minY) > heightMargin
        let contentXScale = windowWidth / max(Double(contentBounds.width) / backingScale, 1.0)
        let contentYScale = windowHeight / max(Double(contentBounds.height) / backingScale, 1.0)
        let scaleSpread = abs(contentXScale - contentYScale) / max(contentXScale, contentYScale)
        bordersDetected = narrowedBothAxes && scaleSpread <= Self.borderScaleTolerance

        if bordersDetected {
            xScale = contentXScale
            yScale = contentYScale
        } else {
            xScale = 1.0
            yScale = 1.0
        }
    }

    func element(text: String, bbox: CGRect, confidence: Float) -> RawTextElement {
        RawTextElement(
            text: text,
            tapX: (bbox.midX * windowWidth) * xScale,
            textTopY: ((1.0 - bbox.maxY) * imagePointHeight) * yScale,
            textBottomY: ((1.0 - bbox.minY) * imagePointHeight) * yScale,
            bboxWidth: bbox.width * windowWidth * xScale,
            confidence: confidence
        )
    }

    /// The window point for pixel (`x`, `y`) of the captured frame: the point
    /// `element(text:bbox:confidence:)` gives text drawn at that pixel, so a
    /// viewer click on something lands where `tap` on its text would, Larger
    /// display borders included.
    func windowPoint(pixelX x: Double, pixelY y: Double) -> CGPoint {
        CGPoint(x: x / backingScale * xScale, y: y / backingScale * yScale)
    }

    /// Whether the element's tap point falls inside the window.
    func contains(_ element: RawTextElement) -> Bool {
        let midY = (element.textTopY + element.textBottomY) / 2
        return element.tapX >= 0 && element.tapX < windowWidth && midY >= 0 && midY < windowHeight
    }
}
