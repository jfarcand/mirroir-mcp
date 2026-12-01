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
// ABOUTME: Hextile encoding (RFB encoding 5): 16x16 tiles sent raw, solid, or as a background with one-colour or coloured subrectangles.
// ABOUTME: Tracks background/foreground carry-over between tiles exactly as rfbproto allows, and falls back to a raw tile when that is smaller.

import Foundation

/// Hextile encoder.
enum RFBHextileEncoder {
    /// Tile edge in pixels.
    static let tileSize = 16
    /// Distinct colours past which a tile goes raw without searching for subrects.
    private static let maxTrackedColours = 32
    /// Subrectangles one tile can count (U8).
    private static let maxSubrects = 255

    /// Subencoding mask bits.
    enum Mask {
        /// The tile is raw pixels; the other bits are irrelevant.
        static let raw: UInt8 = 1
        /// A background pixel follows.
        static let backgroundSpecified: UInt8 = 2
        /// A foreground pixel follows (only without SubrectsColoured).
        static let foregroundSpecified: UInt8 = 4
        /// A subrectangle count and the subrectangles follow.
        static let anySubrects: UInt8 = 8
        /// Each subrectangle carries its own pixel value.
        static let subrectsColoured: UInt8 = 16
    }

    /// One subrectangle of a tile, in tile coordinates.
    private struct Subrect {
        let colour: UInt32
        let x: Int
        let y: Int
        let width: Int
        let height: Int
    }

    /// What the previous tile leaves for the next one to reuse.
    private struct CarryState {
        var background: UInt32?
        var foreground: UInt32?
    }

    /// The Hextile body for `rect`, which must lie inside the frame.
    static func encode(_ frame: RFBFrameView, rect: RFBRect, converter: RFBPixelConverter) -> [UInt8] {
        var out: [UInt8] = []
        var carry = CarryState()
        for tileY in stride(from: rect.y, to: rect.y + rect.height, by: tileSize) {
            for tileX in stride(from: rect.x, to: rect.x + rect.width, by: tileSize) {
                let tile = RFBRect(x: tileX, y: tileY,
                                   width: min(tileSize, rect.x + rect.width - tileX),
                                   height: min(tileSize, rect.y + rect.height - tileY))
                encodeTile(frame, tile: tile, converter: converter, carry: &carry, into: &out)
            }
        }
        return out
    }

    private static func encodeTile(_ frame: RFBFrameView, tile: RFBRect, converter: RFBPixelConverter,
                                   carry: inout CarryState, into out: inout [UInt8]) {
        let pixels = converter.values(of: frame, in: tile)
        guard let colours = colourCounts(pixels) else {
            appendRaw(frame, tile: tile, converter: converter, carry: &carry, into: &out)
            return
        }
        // The most frequent colour as background leaves the fewest subrect pixels.
        let background = colours.max { $0.count < $1.count }?.colour ?? pixels[0]
        var mask: UInt8 = 0
        if carry.background != background { mask |= Mask.backgroundSpecified }
        if colours.count == 1 {
            out.append(mask)
            if mask & Mask.backgroundSpecified != 0 { converter.append(background, to: &out) }
            // A tile without subrects keeps the carried foreground valid.
            carry.background = background
            return
        }
        let subrects = findSubrects(pixels, width: tile.width, height: tile.height, background: background)
        let monochrome = colours.count == 2
        let bpp = converter.format.bytesPerPixel
        var size = 1 + 1 + (mask & Mask.backgroundSpecified != 0 ? bpp : 0)
        let foreground = monochrome ? subrects[0].colour : nil
        if monochrome {
            if carry.foreground != foreground { mask |= Mask.foregroundSpecified; size += bpp }
            size += subrects.count * 2
        } else {
            size += subrects.count * (bpp + 2)
        }
        guard subrects.count <= maxSubrects, size < 1 + tile.width * tile.height * bpp else {
            appendRaw(frame, tile: tile, converter: converter, carry: &carry, into: &out)
            return
        }
        mask |= Mask.anySubrects | (monochrome ? 0 : Mask.subrectsColoured)
        out.append(mask)
        if mask & Mask.backgroundSpecified != 0 { converter.append(background, to: &out) }
        if mask & Mask.foregroundSpecified != 0, let foreground { converter.append(foreground, to: &out) }
        out.append(UInt8(subrects.count))
        for subrect in subrects {
            if !monochrome { converter.append(subrect.colour, to: &out) }
            out.append(UInt8(subrect.x << 4 | subrect.y))
            out.append(UInt8((subrect.width - 1) << 4 | (subrect.height - 1)))
        }
        carry.background = background
        // SubrectsColoured leaves no foreground to carry.
        carry.foreground = foreground
    }

    /// A raw tile: no carry-over survives it.
    private static func appendRaw(_ frame: RFBFrameView, tile: RFBRect, converter: RFBPixelConverter,
                                  carry: inout CarryState, into out: inout [UInt8]) {
        out.append(Mask.raw)
        converter.appendPixels(of: frame, in: tile, to: &out)
        carry = CarryState()
    }

    /// Each distinct colour with its pixel count, or nil past `maxTrackedColours`.
    private static func colourCounts(_ pixels: [UInt32]) -> [(colour: UInt32, count: Int)]? {
        var counts: [(colour: UInt32, count: Int)] = []
        for pixel in pixels {
            if let index = counts.firstIndex(where: { $0.colour == pixel }) {
                counts[index].count += 1
            } else {
                guard counts.count < maxTrackedColours else { return nil }
                counts.append((pixel, 1))
            }
        }
        return counts
    }

    /// Cover every non-background pixel with single-colour rectangles: scan
    /// in row order, grow right along the row, then down while whole rows match.
    private static func findSubrects(_ pixels: [UInt32], width: Int, height: Int,
                                     background: UInt32) -> [Subrect] {
        var covered = [Bool](repeating: false, count: pixels.count)
        var subrects: [Subrect] = []
        func free(_ x: Int, _ y: Int, _ colour: UInt32) -> Bool {
            let index = y * width + x
            return !covered[index] && pixels[index] == colour
        }
        for y in 0..<height {
            for x in 0..<width {
                let colour = pixels[y * width + x]
                guard colour != background, !covered[y * width + x] else { continue }
                var right = x + 1
                while right < width, free(right, y, colour) { right += 1 }
                var bottom = y + 1
                while bottom < height, (x..<right).allSatisfy({ free($0, bottom, colour) }) { bottom += 1 }
                for row in y..<bottom {
                    for column in x..<right { covered[row * width + column] = true }
                }
                subrects.append(Subrect(colour: colour, x: x, y: y, width: right - x, height: bottom - y))
            }
        }
        return subrects
    }
}
