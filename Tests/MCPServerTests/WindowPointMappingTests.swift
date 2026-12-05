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
// ABOUTME: Tests for WindowPointMapping's display-mode border decision and its scales.
// ABOUTME: Pins the dark-screen bounds measured on an iPhone 16 so they never scale taps again.

import CoreGraphics
import Foundation
import HelperLib
import Testing
@testable import mirroir_mcp

@Suite("WindowPointMapping")
struct WindowPointMappingTests {

    /// The iPhone 16 window and frame of 2026-12-02: 212x471 pt captured at
    /// about 2.83 pixels per point.
    private let windowSize = CGSize(width: 212, height: 471)
    private let imageWidth = 600
    private let imageHeight = 1340

    @Test("dark screen narrowed unevenly on both axes is not scaled")
    func darkScreenBothAxesIsIdentity() {
        // WhatsApp search results: text ends early on a black background.
        let mapping = WindowPointMapping(
            imageWidth: imageWidth, imageHeight: imageHeight, windowSize: windowSize,
            contentBounds: CGRect(x: 0, y: 0, width: 501, height: 755))
        #expect(!mapping.bordersDetected)
        #expect(mapping.xScale == 1.0)
        #expect(mapping.yScale == 1.0)
    }

    @Test("narrow dark sliver is not scaled")
    func narrowSliverIsIdentity() {
        let mapping = WindowPointMapping(
            imageWidth: imageWidth, imageHeight: imageHeight, windowSize: windowSize,
            contentBounds: CGRect(x: 0, y: 0, width: 74, height: 712))
        #expect(!mapping.bordersDetected)
        #expect(mapping.xScale == 1.0)
    }

    @Test("status bar point maps to its window position on a dark screen")
    func darkScreenPointStaysInPlace() {
        let mapping = WindowPointMapping(
            imageWidth: imageWidth, imageHeight: imageHeight, windowSize: windowSize,
            contentBounds: CGRect(x: 0, y: 0, width: 501, height: 755))
        // The clock sits at about (36, 52) pt.
        let bbox = CGRect(x: 30.0 / 212.0, y: 1.0 - 56.0 / (1340.0 / (600.0 / 212.0)),
                          width: 12.0 / 212.0, height: 0.01)
        let element = mapping.element(text: "9:23", bbox: bbox, confidence: 1)
        #expect(abs(element.tapX - 36) < 1)
        #expect(element.textTopY < 60)
    }

    /// A zoomed-out 268x593 pt window captured at 532x1176 px, 2026-12-05: the
    /// bezel darkens 16 px on the left and right and the bottom; the detector
    /// reports no top band.
    @Test("a bezel around the content in a zoomed-out window is not scaled")
    func zoomedOutBezelIsIdentity() {
        let mapping = WindowPointMapping(
            imageWidth: 532, imageHeight: 1176, windowSize: CGSize(width: 268, height: 593),
            contentBounds: CGRect(x: 16, y: 0, width: 500, height: 1160))
        #expect(!mapping.bordersDetected)
        #expect(mapping.yScale == 1.0)
        // Calculator's "1" key, drawn at y 460 pt, keeps that y.
        let bbox = CGRect(x: 0.17, y: 1.0 - 465.0 / (1176.0 / (532.0 / 268.0)),
                          width: 0.03, height: 10.0 / (1176.0 / (532.0 / 268.0)))
        let key = mapping.element(text: "1", bbox: bbox, confidence: 1)
        #expect(abs((key.textTopY + key.textBottomY) / 2 - 460) < 1)
    }

    /// A black frame with a gray block where the content is, top-down pixels.
    private func frame(width: Int, height: Int, content: CGRect) -> CGImage? {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        ctx.fill(CGRect(x: content.minX, y: CGFloat(height) - content.maxY,
                        width: content.width, height: content.height))
        return ctx.makeImage()
    }

    /// The 212x471 pt window of 2026-12-05 at 424x942 px, Calculator open: the
    /// bezel leaves 35 px dark on the left and right and 78 px at the bottom.
    /// Detected and mapped as describe_screen does, the "4" key keeps its y.
    @Test("a bezel the detector measures on both sides is not scaled")
    func detectedBezelIsIdentity() throws {
        let image = try #require(frame(width: 424, height: 942,
                                       content: CGRect(x: 35, y: 85, width: 354, height: 779)))
        let mapping = WindowPointMapping(
            imageWidth: 424, imageHeight: 942, windowSize: CGSize(width: 212, height: 471),
            contentBounds: ContentBoundsDetector.detect(image: image))
        #expect(!mapping.bordersDetected)
        #expect(mapping.windowPoint(pixelX: 80, pixelY: 638) == CGPoint(x: 40, y: 319))
    }

    @Test("Larger-mode borders the detector measures on the right and bottom scale")
    func detectedLargerModeScales() throws {
        let image = try #require(frame(width: 820, height: 1796,
                                       content: CGRect(x: 0, y: 0, width: 700, height: 1534)))
        let mapping = WindowPointMapping(
            imageWidth: 820, imageHeight: 1796, windowSize: CGSize(width: 410, height: 898),
            contentBounds: ContentBoundsDetector.detect(image: image))
        #expect(mapping.bordersDetected)
        #expect(abs(mapping.yScale - 1796.0 / 1534.0) < 0.01)
    }

    @Test("uniform borders on both axes still scale (Larger display mode)")
    func uniformBordersScale() {
        // 410x898 pt window at 2x with content about 15% smaller on each axis.
        let mapping = WindowPointMapping(
            imageWidth: 820, imageHeight: 1796, windowSize: CGSize(width: 410, height: 898),
            contentBounds: CGRect(x: 0, y: 0, width: 700, height: 1534))
        #expect(mapping.bordersDetected)
        #expect(abs(mapping.xScale - 820.0 / 700.0) < 0.001)
        #expect(abs(mapping.yScale - 1796.0 / 1534.0) < 0.001)
    }

    @Test("full-frame content is not scaled")
    func fullFrameIsIdentity() {
        let mapping = WindowPointMapping(
            imageWidth: imageWidth, imageHeight: imageHeight, windowSize: windowSize,
            contentBounds: CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
        #expect(!mapping.bordersDetected)
        #expect(mapping.yScale == 1.0)
    }
}
