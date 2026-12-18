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
// ABOUTME: Measures where the iPhone's camera cutout (Dynamic Island or notch) sits between the screen's edges in a frame.
// ABOUTME: A cutout off centre means the mirror shows the phone cropped, so controls near one edge cannot be reached.

import CoreGraphics
import Foundation

/// Finds a mirror that shows the iPhone screen cropped (pure transformation).
///
/// iPhone Mirroring has been seen drawing the phone with about 5% of its
/// right side missing while the window itself was the right size
/// (phone-harness#246, macOS 26.6.2): the rightmost Home Screen column and
/// controls near that edge were gone, and taps landed off. A crop moves the
/// whole picture against the screen's outline, and the camera cutout, which
/// iOS always draws in black at the top centre, moves with it. So this
/// compares, on each row through the cutout, the lit width left of it with
/// the lit width right of it.
///
/// Measured on an iPhone with a Dynamic Island (2026-12-18, macOS 27.2.1):
/// real frames read an offset of 0.000 to 0.0006 of the screen's width, and
/// the same frames cropped by 2%, 3% and 5% read about 0.010, 0.016 and 0.026.
/// A screen whose top is dark (a dark app, a black wallpaper) gives no row
/// where the cutout stands out, and a landscape frame has the cutout on its
/// side: both are `inconclusive`, never `offCentre`.
enum MirrorCropDetector {

    /// What a frame says about the mirror's framing.
    enum Verdict: Equatable {
        /// The cutout sits between the screen's edges; `offset` is how far off
        /// centre, as a fraction of the screen's width (positive: to the right).
        case centred(offset: Double)
        /// The cutout sits `offset` of the screen's width off centre: the mirror
        /// shows the phone cropped on the side the cutout moved towards.
        case offCentre(offset: Double)
        /// The frame has no rows that show the cutout against a lit screen.
        case inconclusive
    }

    /// A channel at or below this level counts as dark (0-255).
    static let darkLevel: UInt8 = 40
    /// The top share of the frame searched for the cutout.
    static let topBand = 0.12
    /// How far a row's lit edge may sit inside the frame's lit extent, as a
    /// share of its width, for the row to count: a row through the rounded
    /// corners starts further in and is left out.
    static let edgeTolerance = 0.06
    /// How far from the screen's centre a dark run may sit and still be the
    /// cutout, as a share of the width.
    static let centreTolerance = 0.15
    /// The cutout's width as a share of the screen's width.
    static let cutoutWidth: ClosedRange<Double> = 0.15...0.45
    /// Rows that must show the cutout before the frame decides anything.
    static let minimumRows = 20
    /// The offset, as a share of the width, from which the mirror counts as
    /// cropped: more than ten times what real frames read, below what a 2%
    /// crop reads.
    static let offCentreThreshold = 0.0075

    /// Measure a frame of the mirror window.
    static func verdict(for image: CGImage) -> Verdict {
        guard image.height > image.width, let pixels = RGBAPixels(image) else { return .inconclusive }
        let lit = (0..<pixels.height).map { y in (0..<pixels.width).map { pixels.isLit(x: $0, y: y) } }
        return verdict(litRows: lit)
    }

    /// Measure from a lit mask, row by row (`true` = a lit pixel).
    static func verdict(litRows lit: [[Bool]]) -> Verdict {
        guard let width = lit.first?.count, width > 0,
              let extent = litExtent(lit) else { return .inconclusive }
        let bandRows = Int(Double(lit.count) * topBand)
        let offsets = lit.prefix(bandRows).compactMap { offset(of: $0, extent: extent) }
        guard offsets.count >= minimumRows else { return .inconclusive }
        let median = offsets.sorted()[offsets.count / 2]
        return abs(median) >= offCentreThreshold ? .offCentre(offset: median) : .centred(offset: median)
    }

    /// The columns between the leftmost and the rightmost lit pixel of the frame.
    private static func litExtent(_ lit: [[Bool]]) -> Range<Int>? {
        var low = Int.max, high = Int.min
        for row in lit {
            if let first = row.firstIndex(of: true) { low = min(low, first) }
            if let last = row.lastIndex(of: true) { high = max(high, last + 1) }
        }
        return low < high ? low..<high : nil
    }

    /// How far the cutout sits off centre on one row, or nil when the row
    /// does not show it between two lit edges.
    static func offset(of row: [Bool], extent: Range<Int>) -> Double? {
        guard let left = row.firstIndex(of: true), let lastLit = row.lastIndex(of: true) else { return nil }
        let right = lastLit + 1
        let width = Double(extent.count)
        guard Double(left - extent.lowerBound) <= edgeTolerance * width,
              Double(extent.upperBound - right) <= edgeTolerance * width,
              let cutout = widestCentralDarkRun(row, between: left..<right, extent: extent) else { return nil }
        guard cutoutWidth.contains(Double(cutout.count) / width) else { return nil }
        let leftSide = cutout.lowerBound - left
        let rightSide = right - cutout.upperBound
        return Double(leftSide - rightSide) / Double(right - left) / 2
    }

    /// The widest run of dark pixels inside `span` whose middle is near the
    /// middle of the frame's lit extent.
    private static func widestCentralDarkRun(_ row: [Bool], between span: Range<Int>,
                                             extent: Range<Int>) -> Range<Int>? {
        let centre = Double(extent.lowerBound + extent.upperBound) / 2
        let tolerance = centreTolerance * Double(extent.count)
        var best: Range<Int>?
        var index = span.lowerBound
        while index < span.upperBound {
            guard !row[index] else { index += 1; continue }
            var end = index
            while end < span.upperBound, !row[end] { end += 1 }
            let middle = Double(index + end) / 2
            if abs(middle - centre) < tolerance, end - index > (best?.count ?? 0) { best = index..<end }
            index = end
        }
        return best
    }
}

/// A frame drawn into 8-bit RGBA, so every pixel is read the same way
/// whatever the source image's format.
private struct RGBAPixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage) {
        let width = image.width
        let height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        bytes = buffer
    }

    /// Whether any colour channel of the pixel is brighter than `darkLevel`.
    func isLit(x: Int, y: Int) -> Bool {
        let base = (y * width + x) * 4
        return max(bytes[base], bytes[base + 1], bytes[base + 2]) > MirrorCropDetector.darkLevel
    }
}
