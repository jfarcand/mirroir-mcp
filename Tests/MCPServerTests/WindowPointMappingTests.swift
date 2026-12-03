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
