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
// ABOUTME: Tests for the viewer's own tile diff: what changed since a client's last update, found against a private copy.
// ABOUTME: Covers an unchanged frame, one changed pixel, merged neighbours, partial edge tiles and the copy after sending.

import XCTest
@testable import mirroir_mcp

final class ViewerTileBaselineTests: XCTestCase {

    private func frame(width: Int = 100, height: Int = 70, changed: Set<[Int]> = []) -> TestFrame {
        TestFrame(width: width, height: height, rowPadding: 12) { x, y in
            changed.contains([x, y]) ? (255, 0, 0) : (UInt8(x & 0xFF), UInt8(y & 0xFF), 40)
        }
    }

    func testAnUnchangedFrameHasNothingToSend() throws {
        let base = frame()
        let baseline = try base.withView { ViewerTileBaseline(copying: $0, tileSize: 32) }
        XCTAssertEqual(try frame().withView { baseline.changedRects(in: $0) }, [])
    }

    func testOneChangedPixelIsOneTile() throws {
        let baseline = try frame().withView { ViewerTileBaseline(copying: $0, tileSize: 32) }
        let rects = try frame(changed: [[40, 10]]).withView { baseline.changedRects(in: $0) }
        XCTAssertEqual(rects, [RFBRect(x: 32, y: 0, width: 32, height: 32)])
    }

    func testNeighbouringTilesInARowMergeAndEdgeTilesArePartial() throws {
        let baseline = try frame().withView { ViewerTileBaseline(copying: $0, tileSize: 32) }
        let rects = try frame(changed: [[5, 5], [40, 5], [99, 69]]).withView { baseline.changedRects(in: $0) }
        XCTAssertEqual(rects, [RFBRect(x: 0, y: 0, width: 64, height: 32),
                               RFBRect(x: 96, y: 64, width: 4, height: 6)])
    }

    func testSentTilesBecomeTheNewBaseline() throws {
        var baseline = try frame().withView { ViewerTileBaseline(copying: $0, tileSize: 32) }
        let next = frame(changed: [[40, 10], [70, 50]])
        let sent = try next.withView { view -> [RFBRect] in
            let rects = baseline.changedRects(in: view)
            baseline.update(from: view, rects: [rects[0]])
            return rects
        }
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(try next.withView { baseline.changedRects(in: $0) }, [sent[1]],
                       "only the tile not sent is still owed")
    }

    func testAFrameOfAnotherSizeIsSentWhole() throws {
        let baseline = try frame().withView { ViewerTileBaseline(copying: $0, tileSize: 32) }
        let turned = frame(width: 70, height: 100)
        XCTAssertEqual(try turned.withView { baseline.changedRects(in: $0) }, [RFBRect(x: 0, y: 0, width: 70, height: 100)])
    }
}
