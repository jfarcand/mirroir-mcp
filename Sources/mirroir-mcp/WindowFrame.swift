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
// ABOUTME: One captured frame of the target window: a retained BGRA pixel buffer, its geometry, dirty rects and sequence.
// ABOUTME: Lends the pixels to the RFB encoders only while the buffer is locked, and maps a frame pixel to a tap point.

import CoreGraphics
import CoreVideo
import Foundation
import HelperLib

/// One complete frame of the target window from a `WindowFrameStreaming`.
///
/// `@unchecked Sendable`: `CVPixelBuffer` is not marked Sendable, but a frame's
/// buffer comes from the capture's pool and nothing writes it after delivery.
/// Every reader goes through `withFrameView`, which locks it read-only, so
/// frames may be handed between the delivery queue, the encoder and the
/// client queues. Holding a frame holds one of the capture's pool buffers:
/// keep only the latest one.
struct WindowFrame: @unchecked Sendable {
    /// The pixels: 32-bit BGRA, sRGB.
    let pixelBuffer: CVPixelBuffer
    /// Frame size in pixels.
    let pixelWidth: Int
    let pixelHeight: Int
    /// The window the frame shows.
    let windowID: CGWindowID
    /// That window's size in points, as the bridge read it when the stream was
    /// configured for this pixel size: the space `tap` takes.
    let windowSize: CGSize
    /// Regions that changed since the previous frame (sequence - 1), in frame
    /// pixels. A subscriber that skipped frames must take the union of the
    /// skipped frames' rects, or send the whole frame.
    let dirtyRects: [RFBRect]
    /// Increases by one per delivered frame, across stream restarts.
    let sequence: UInt64
    /// When the frame was delivered, in `DispatchTime` nanoseconds.
    let deliveredAt: UInt64

    /// The whole frame as a rectangle.
    var bounds: RFBRect { RFBRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight) }

    /// Frame pixels per window point.
    var backingScale: Double { windowSize.width > 0 ? Double(pixelWidth) / windowSize.width : 1 }

    /// Run `body` with the pixels lent as an `RFBFrameView`, the buffer locked
    /// read-only for the duration. The view must not escape `body`. Nil when
    /// the buffer cannot be locked or is too small for its geometry.
    func withFrameView<Result>(_ body: (RFBFrameView) throws -> Result) rethrows -> Result? {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bytes = UnsafeRawBufferPointer(start: base, count: rowBytes * CVPixelBufferGetHeight(pixelBuffer))
        guard let view = RFBFrameView(bytes: bytes, width: pixelWidth, height: pixelHeight,
                                      bytesPerRow: rowBytes) else { return nil }
        return try body(view)
    }

    /// A copy of the pixels as a `CGImage` (sRGB), for the content-bounds
    /// detector or a still. Nil when the buffer cannot be read.
    func makeImage() -> CGImage? {
        withFrameView { view -> CGImage? in
            let rowBytes = view.width * RFBFrameView.bytesPerPixel
            var pixels = Data(capacity: rowBytes * view.height)
            for row in 0..<view.height {
                let start = view.offset(x: 0, y: row)
                pixels.append(contentsOf: view.bytes[start..<(start + rowBytes)])
            }
            let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                | CGImageAlphaInfo.noneSkipFirst.rawValue)
            guard let provider = CGDataProvider(data: pixels as CFData),
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            return CGImage(width: view.width, height: view.height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: rowBytes, space: space, bitmapInfo: bitmapInfo, provider: provider,
                           decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        } ?? nil
    }

    /// The mapping from this frame's pixels to window points, with Larger
    /// display borders detected on this frame's pixels. It redraws the whole
    /// frame, so build it when the geometry changes, not per pointer event.
    func pointMapping() -> WindowPointMapping {
        let contentBounds = makeImage().map(ContentBoundsDetector.detect(image:))
            ?? CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        return WindowPointMapping(imageWidth: pixelWidth, imageHeight: pixelHeight,
                                  windowSize: windowSize, contentBounds: contentBounds)
    }
}
