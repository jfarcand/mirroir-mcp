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
// ABOUTME: Resizes screenshot PNG data to a target width for vision API payloads.
// ABOUTME: Returns the resized image and a scale factor for mapping coordinates back to window points.

import CoreGraphics
import Foundation
import HelperLib
import ImageIO

/// Resizes PNG screenshot data for vision API calls and provides coordinate scaling.
enum ImageResizer {

    /// Result of a resize operation.
    struct ResizeResult {
        /// Resized PNG as raw data.
        let data: Data
        /// Resized PNG as base64-encoded string.
        let base64: String
        /// Scale factor to convert vision-image coordinates back to window points.
        /// Usage: `windowX = visionX * scaleX`, `windowY = visionY * scaleY`.
        let scaleX: Double
        let scaleY: Double
        /// Resized image width in pixels (for communicating to the vision model).
        let width: Int
        /// Resized image height in pixels (for communicating to the vision model).
        let height: Int
    }

    /// Resize PNG data to a target width, maintaining aspect ratio.
    ///
    /// - Parameters:
    ///   - pngData: Original screenshot as PNG data (typically Retina resolution).
    ///   - targetWidth: Desired width in pixels for the resized image.
    ///   - windowSize: Window size in points (for computing scale factors).
    /// - Returns: The resized image data and coordinate scale factors, or nil on failure.
    static func resize(pngData: Data, targetWidth: Int, windowSize: CGSize) -> ResizeResult? {
        guard let imageSource = CGImageSourceCreateWithData(pngData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
        else { return nil }

        let originalWidth = cgImage.width
        let originalHeight = cgImage.height
        guard originalWidth > 0, originalHeight > 0 else { return nil }

        let aspectRatio = Double(originalHeight) / Double(originalWidth)
        let targetHeight = Int(Double(targetWidth) * aspectRatio)

        guard let resizedImage = ImageCodec.redraw(cgImage, width: targetWidth, height: targetHeight),
              let pngResult = ImageCodec.encodePNG(resizedImage) else { return nil }
        let scaleX = Double(windowSize.width) / Double(targetWidth)
        let scaleY = Double(windowSize.height) / Double(targetHeight)

        return ResizeResult(
            data: pngResult,
            base64: pngResult.base64EncodedString(),
            scaleX: scaleX,
            scaleY: scaleY,
            width: targetWidth,
            height: targetHeight
        )
    }
}
