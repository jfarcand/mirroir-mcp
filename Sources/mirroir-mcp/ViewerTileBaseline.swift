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
// ABOUTME: What one non-H.264 viewer client last received, as a private copy of the pixels, and the tiles that changed since.
// ABOUTME: ScreenCaptureKit marks every frame wholly dirty, so the viewer finds the changed regions itself.

import Foundation

/// A copy of the pixels last sent to one client, in BGRA, rows packed.
///
/// ScreenCaptureKit reports every frame of the mirror as one whole-frame
/// dirty rect (measured on the XR and the iPhone 16), so sending its dirty
/// rects would resend the whole screen on every update. A client that takes
/// Raw, Hextile or Tight gets only the tiles that differ from what it last
/// received. The copy lives in this process's own memory, never in a capture
/// buffer, which belongs to the capture's small pool.
struct ViewerTileBaseline {
    /// Size of the copied frame, in pixels.
    let width: Int
    let height: Int
    /// Side of a tile, in pixels.
    let tileSize: Int
    private var pixels: [UInt8]

    private var rowBytes: Int { width * RFBFrameView.bytesPerPixel }

    /// A baseline holding a copy of `view`.
    init(copying view: RFBFrameView, tileSize: Int) {
        width = view.width
        height = view.height
        self.tileSize = max(tileSize, 1)
        pixels = [UInt8](repeating: 0, count: view.width * view.height * RFBFrameView.bytesPerPixel)
        update(from: view, rects: [view.bounds])
    }

    /// Whether `view` has this baseline's size, so it can be diffed against it.
    func matches(_ view: RFBFrameView) -> Bool {
        view.width == width && view.height == height
    }

    /// The regions of `view` that differ from the baseline: changed tiles,
    /// with neighbours in the same tile row merged into one rectangle.
    /// Empty when nothing changed. `view` must have the baseline's size.
    func changedRects(in view: RFBFrameView) -> [RFBRect] {
        guard matches(view) else { return [view.bounds] }
        var rects: [RFBRect] = []
        for top in stride(from: 0, to: height, by: tileSize) {
            let tileHeight = min(tileSize, height - top)
            var runStart: Int?
            for left in stride(from: 0, to: width, by: tileSize) {
                let tileWidth = min(tileSize, width - left)
                let changed = differs(view, x: left, y: top, width: tileWidth, height: tileHeight)
                if changed, runStart == nil { runStart = left }
                if !changed, let start = runStart {
                    rects.append(RFBRect(x: start, y: top, width: left - start, height: tileHeight))
                    runStart = nil
                }
            }
            if let start = runStart {
                rects.append(RFBRect(x: start, y: top, width: width - start, height: tileHeight))
            }
        }
        return rects
    }

    /// Copy `rects` of `view` into the baseline, after they were sent.
    mutating func update(from view: RFBFrameView, rects: [RFBRect]) {
        guard matches(view) else { return }
        let packedRowBytes = rowBytes
        pixels.withUnsafeMutableBytes { destination in
            for rect in rects {
                guard let clipped = rect.clipped(toWidth: width, height: height) else { continue }
                let length = clipped.width * RFBFrameView.bytesPerPixel
                for row in clipped.y..<(clipped.y + clipped.height) {
                    let source = view.offset(x: clipped.x, y: row)
                    let target = row * packedRowBytes + clipped.x * RFBFrameView.bytesPerPixel
                    guard let from = view.bytes.baseAddress, let to = destination.baseAddress else { return }
                    (to + target).copyMemory(from: from + source, byteCount: length)
                }
            }
        }
    }

    /// Whether the tile at (`x`, `y`) of `view` differs from the baseline.
    private func differs(_ view: RFBFrameView, x: Int, y: Int, width tileWidth: Int, height tileHeight: Int) -> Bool {
        let length = tileWidth * RFBFrameView.bytesPerPixel
        let packedRowBytes = rowBytes
        return pixels.withUnsafeBytes { baseline -> Bool in
            guard let current = view.bytes.baseAddress, let previous = baseline.baseAddress else { return true }
            for row in y..<(y + tileHeight) {
                let source = view.offset(x: x, y: row)
                let target = row * packedRowBytes + x * RFBFrameView.bytesPerPixel
                if memcmp(current + source, previous + target, length) != 0 { return true }
            }
            return false
        }
    }
}
