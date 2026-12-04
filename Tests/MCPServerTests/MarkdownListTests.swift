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
// ABOUTME: Tests MarkdownList's bullet and key-value readers, and the pattern parsers that share them.
// ABOUTME: COMPONENT.md, recipe and APP.md sections must read a list the same way.

import XCTest
@testable import mirroir_mcp

final class MarkdownListTests: XCTestCase {

    func testBulletsAreTrimmedAndEmptyItemsSkipped() {
        let text = """
            Intro line
            - first
              -   second
            -
            -
            not a bullet
            -third
            """
        XCTAssertEqual(MarkdownList.bullets(in: text), ["first", "second"])
    }

    func testKeyValuesReadBothShapesAndSkipAnEmptyKey() {
        let text = """
            - type: infinite-scroll
            backtrack: tap-back-chevron
            : orphan
            no colon here
            - url: https://example.com/a:b
            - type: drill-down
            """
        XCTAssertEqual(MarkdownList.keyValues(in: text), [
            "type": "drill-down",
            "backtrack": "tap-back-chevron",
            "url": "https://example.com/a:b",
        ])
    }

    func testKeyValuePairsKeepTheWrittenOrder() {
        let pairs = MarkdownList.keyValuePairs(in: "- Orientation: vertical\n- orientation: horizontal")
        XCTAssertEqual(pairs.map(\.key), ["Orientation", "orientation"])
        XCTAssertEqual(pairs.map(\.value), ["vertical", "horizontal"])
    }

    func testComponentVisualPatternSkipsAnEmptyBullet() {
        let content = """
            ---
            name: visual-gap
            ---

            ## Visual Pattern

            - first
            -
            - second
            """
        let definition = ComponentSkillParser.parse(content: content, fallbackName: "fallback")
        XCTAssertEqual(definition.visualPattern, ["first", "second"])
    }

    func testComponentWithoutFrontMatterReadsItsBody() {
        let content = """
            ## Description

            A row with no front matter.

            ## Match Rules

            - min_elements: 2
            """
        let definition = ComponentSkillParser.parse(content: content, fallbackName: "bare-row")
        XCTAssertEqual(definition.name, "bare-row")
        XCTAssertEqual(definition.description, "A row with no front matter.")
        XCTAssertEqual(definition.matchRules.minElements, 2)
    }

    func testRecipeComponentListSkipsAnEmptyBullet() throws {
        let content = """
            ---
            name: gap-recipe
            ---

            ## Description

            A recipe whose list has a gap.

            ## Required Components

            - feed-post
            -
            - action-bar
            """
        let recipe = try XCTUnwrap(RecipeParser.parse(content: content))
        XCTAssertEqual(recipe.requiredComponents, ["feed-post", "action-bar"])
    }
}
