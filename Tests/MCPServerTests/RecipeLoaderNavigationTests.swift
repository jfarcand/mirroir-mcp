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
// ABOUTME: Tests the navigation model and front matter a recipe declares; a scroll limit below one is ignored.
// ABOUTME: The calibration loop runs over that limit, so a recipe cannot make its range invalid.

import XCTest
@testable import mirroir_mcp

final class RecipeLoaderNavigationTests: XCTestCase {

    private func recipe(limit: String) -> String {
        """
        ---
        version: 1
        name: test-feed
        platform: ios
        ---

        # Test Feed

        ## Description

        A feed used to test the navigation model.

        ## Required Components

        - feed-post

        ## Navigation Model

        - type: infinite-scroll
        - calibration_scroll_limit: \(limit)
        """
    }

    func testAPositiveLimitIsKept() throws {
        let parsed = try XCTUnwrap(RecipeParser.parse(content: recipe(limit: "2")))
        XCTAssertEqual(parsed.navigationModel.calibrationScrollLimit, 2)
        XCTAssertEqual(parsed.navigationModel.type, "infinite-scroll")
    }

    func testFrontMatterCommentsFollowYamlRules() throws {
        let content = """
        ---
        # a comment line is not a key
        name: commented-feed   # inline comment
        platform: ios
        ---

        ## Description

        A feed whose front matter carries comments.
        """
        let parsed = try XCTUnwrap(RecipeParser.parse(content: content))
        XCTAssertEqual(parsed.name, "commented-feed")
        XCTAssertEqual(parsed.platform, "ios")
    }

    func testALimitBelowOneIsIgnored() throws {
        for limit in ["0", "-1", "many"] {
            let parsed = try XCTUnwrap(RecipeParser.parse(content: recipe(limit: limit)))
            XCTAssertNil(parsed.navigationModel.calibrationScrollLimit, limit)
        }
    }
}
