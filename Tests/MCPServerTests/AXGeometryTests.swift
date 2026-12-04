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
// ABOUTME: Tests reading points and sizes out of Accessibility values built with AXValueCreate.
// ABOUTME: A value of another type, or the other geometry, reads as nil instead of trapping.

import ApplicationServices
import XCTest
@testable import mirroir_mcp

final class AXGeometryTests: XCTestCase {

    func testAPointAndASizeReadBack() throws {
        var point = CGPoint(x: 12, y: 34)
        var size = CGSize(width: 56, height: 78)
        let pointValue = try XCTUnwrap(AXValueCreate(.cgPoint, &point))
        let sizeValue = try XCTUnwrap(AXValueCreate(.cgSize, &size))
        XCTAssertEqual(AXGeometry.point(pointValue), point)
        XCTAssertEqual(AXGeometry.size(sizeValue), size)
    }

    func testAValueOfAnotherTypeReadsAsNil() {
        XCTAssertNil(AXGeometry.point("not a value" as CFString))
        XCTAssertNil(AXGeometry.size(42 as CFNumber))
    }

    func testTheOtherGeometryReadsAsNil() throws {
        var point = CGPoint(x: 1, y: 2)
        let pointValue = try XCTUnwrap(AXValueCreate(.cgPoint, &point))
        XCTAssertNil(AXGeometry.size(pointValue))
    }
}
