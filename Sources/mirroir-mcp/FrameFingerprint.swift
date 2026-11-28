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
// ABOUTME: Reduces a captured PNG frame to its decoded pixel bytes for equality comparison.
// ABOUTME: Lets ScreenCapture detect a settled frame without comparing encoder-dependent PNG bytes.

import CoreGraphics
import Foundation
import ImageIO

/// Reduces an encoded screenshot to a value that compares equal only when the
/// two frames show the same pixels (pure transformation pattern).
///
/// Comparing the PNG bytes directly is not reliable: two encodings of identical
/// pixels can differ, and any metadata the encoder writes changes with every
/// capture. Decoding to raw pixels sidesteps both problems, so a comparison
/// answers the question actually being asked — "has the screen stopped
/// changing?" — rather than "did the encoder emit the same file?".
enum FrameFingerprint {

    /// Decode a PNG frame to its raw pixel bytes.
    ///
    /// Returns `nil` when the data is not a decodable image, in which case the
    /// caller must treat the comparison as inconclusive rather than as a match —
    /// two undecodable frames are not evidence that the screen has settled.
    static func pixels(of png: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let provider = image.dataProvider,
              let pixels = provider.data
        else { return nil }
        return pixels as Data
    }

    /// Whether two encoded frames show the same pixels.
    ///
    /// Returns `false` when either frame fails to decode, so an unreadable
    /// capture never counts as "settled".
    static func sameContent(_ lhs: Data, _ rhs: Data) -> Bool {
        guard let left = pixels(of: lhs), let right = pixels(of: rhs) else { return false }
        return left == right
    }

    /// Whether two encoded frames show the same pixels in a band of rows,
    /// given as fractions of the frame height. What changes outside the band
    /// (a status-bar clock, say) does not count.
    ///
    /// Returns `false` when either frame fails to decode or the two differ in
    /// size, so frames that cannot be compared are never taken for the same.
    static func sameRows(_ lhs: Data, _ rhs: Data, band: ClosedRange<Double>) -> Bool {
        guard let left = rows(of: lhs, band: band), let right = rows(of: rhs, band: band) else {
            return false
        }
        return left.width == right.width && left.pixels == right.pixels
    }

    /// The share of pixels inside `band` that differ between two frames by
    /// more than `levelThreshold` on any channel: 0 for the same picture, near
    /// 0 for a scroll indicator flashing over still content, and a large share
    /// after a scroll. Nil when either frame fails to decode or the two differ
    /// in size, so frames that cannot be compared decide nothing.
    static func changedShare(_ lhs: Data, _ rhs: Data, band: ClosedRange<Double>,
                             levelThreshold: UInt8 = 24) -> Double? {
        guard let left = rows(of: lhs, band: band), let right = rows(of: rhs, band: band),
              left.width == right.width, left.pixels.count == right.pixels.count,
              left.pixels.count >= 4 else { return nil }
        var changed = 0
        let pixelCount = left.pixels.count / 4
        left.pixels.withUnsafeBytes { a in
            right.pixels.withUnsafeBytes { b in
                for pixel in 0 ..< pixelCount {
                    let base = pixel * 4
                    for channel in 0 ..< 3 {
                        let x = a[base + channel], y = b[base + channel]
                        if (x > y ? x - y : y - x) > levelThreshold { changed += 1; break }
                    }
                }
            }
        }
        return Double(changed) / Double(pixelCount)
    }

    /// The pixel bytes of the rows inside `band`, with the frame's width.
    private static func rows(of png: Data, band: ClosedRange<Double>) -> (width: Int, pixels: Data)? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let data = image.dataProvider?.data as Data?,
              image.height > 0 else { return nil }
        let height = Double(image.height)
        let first = max(0, min(image.height, Int((height * band.lowerBound).rounded(.down))))
        let last = max(first, min(image.height, Int((height * band.upperBound).rounded(.up))))
        let range = (first * image.bytesPerRow) ..< min(data.count, last * image.bytesPerRow)
        guard range.lowerBound <= range.upperBound else { return nil }
        return (image.width, data.subdata(in: range))
    }
}
