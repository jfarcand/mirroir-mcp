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
// ABOUTME: Tests for the authorization value types: the canonical form of a resource identifier.
// ABOUTME: Case, default port, trailing slash, and the URLs refused as resources.

import XCTest
@testable import mirroir_mcp

final class AuthModelsTests: XCTestCase {

    func testAResourceIsCanonicalized() {
        let expected = "https://phone.example.com/mcp"
        for text in ["https://phone.example.com/mcp", "HTTPS://Phone.Example.COM/mcp", "https://phone.example.com:443/mcp",
                     "https://phone.example.com/mcp/", "https://phone.example.com/mcp//"] {
            XCTAssertEqual(ResourceIdentifier(text)?.canonical, expected, text)
        }
        XCTAssertEqual(ResourceIdentifier("https://phone.example.com/MCP")?.canonical,
                       "https://phone.example.com/MCP", "the path keeps its case")
    }

    func testTheRootAndAnExplicitPortKeepTheirForm() {
        XCTAssertEqual(ResourceIdentifier("https://phone.example.com/")?.canonical, "https://phone.example.com")
        XCTAssertEqual(ResourceIdentifier("https://phone.example.com")?.canonical, "https://phone.example.com")
        XCTAssertEqual(ResourceIdentifier("https://localhost:8443/rfb")?.canonical, "https://localhost:8443/rfb")
    }

    func testEqualIdentifiersCompareEqual() {
        XCTAssertEqual(ResourceIdentifier("https://A.example/mcp/"), ResourceIdentifier("https://a.example:443/mcp"))
        XCTAssertNotEqual(ResourceIdentifier("https://a.example/mcp"), ResourceIdentifier("https://a.example/rfb"))
        XCTAssertNotEqual(ResourceIdentifier("https://a.example/mcp"), ResourceIdentifier("https://a.example:8443/mcp"))
    }

    func testURLsThatAreNotResourcesAreRefused() {
        for text in ["http://phone.example.com/mcp", "https:///mcp", "https://user@phone.example.com/mcp",
                     "https://user:pw@phone.example.com/mcp", "https://phone.example.com/mcp?x=1",
                     "https://phone.example.com/mcp#f", "phone.example.com/mcp", "", "mcp"] {
            XCTAssertNil(ResourceIdentifier(text), text)
        }
    }

    func testTheURLAndDescriptionAreTheCanonicalText() {
        let resource = ResourceIdentifier("HTTPS://A.example/mcp/")
        XCTAssertEqual(resource?.url?.absoluteString, "https://a.example/mcp")
        XCTAssertEqual(resource?.description, "https://a.example/mcp")
    }
}
