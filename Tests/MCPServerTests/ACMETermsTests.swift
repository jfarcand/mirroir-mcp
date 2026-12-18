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
// ABOUTME: Tests for ACMETerms: one GET of the directory, its meta.termsOfService, and every way the directory can fail.
// ABOUTME: The authority is ScriptedACMETransport; Pebble's real directory is read by ACMEPebbleIssuanceTests.

import XCTest
@testable import mirroir_mcp

final class ACMETermsTests: XCTestCase {

    private let directory = URL(string: ScriptedACMETransport.base + "/dir")

    func testTheTermsComeFromOneGetOfTheDirectory() throws {
        let terms = "https://letsencrypt.org/documents/LE-SA-v1.5.pdf"
        let transport = ScriptedACMETransport { _, _, _ in
            ScriptedACMETransport.response(200, ScriptedACMETransport.directory(terms: terms))
        }
        XCTAssertEqual(try ACMETerms.fetch(directoryURL: try XCTUnwrap(directory), transport: transport), terms)
        XCTAssertEqual(transport.requests.map(\.url), [ScriptedACMETransport.base + "/dir"])
        XCTAssertNil(transport.requests.first?.body, "a GET, signed by nothing")
    }

    func testADirectoryWithoutTermsAsksForNoAgreement() throws {
        let transport = ScriptedACMETransport { _, _, _ in
            ScriptedACMETransport.response(200, ScriptedACMETransport.directory())
        }
        XCTAssertNil(try ACMETerms.fetch(directoryURL: try XCTUnwrap(directory), transport: transport))
    }

    func testAStatusOrABodyThatIsNotADirectoryFails() throws {
        let url = try XCTUnwrap(directory)
        let refused = ScriptedACMETransport { _, _, _ in ScriptedACMETransport.response(503) }
        XCTAssertThrowsError(try ACMETerms.fetch(directoryURL: url, transport: refused)) {
            XCTAssertEqual($0 as? ACMEError, .unexpected("the directory answered HTTP 503"))
        }
        let garbled = ScriptedACMETransport { _, _, _ in ScriptedACMETransport.response(200, Data("{}".utf8)) }
        XCTAssertThrowsError(try ACMETerms.fetch(directoryURL: url, transport: garbled)) {
            XCTAssertEqual($0 as? ACMEError, .unexpected("the directory is not an ACME directory"))
        }
        let silent = ScriptedACMETransport { _, _, _ in throw ACMEError.transport("offline") }
        XCTAssertThrowsError(try ACMETerms.fetch(directoryURL: url, transport: silent)) {
            XCTAssertEqual($0 as? ACMEError, .transport("offline"))
        }
    }
}
