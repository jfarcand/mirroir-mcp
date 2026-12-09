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
// ABOUTME: Tests for the URL-encoded form decoder OAuth requests go through.
// ABOUTME: Plus as space, percent escapes, empty pairs, repeated names and malformed escapes.

import XCTest
@testable import mirroir_mcp

final class URLFormCodecTests: XCTestCase {

    func testDecodesNamesAndValues() throws {
        let fields = try URLFormCodec.decode("grant_type=authorization_code&code=abc&redirect_uri=https%3A%2F%2Fa.example%2Fcb")
        XCTAssertEqual(fields, [
            "grant_type": "authorization_code", "code": "abc", "redirect_uri": "https://a.example/cb",
        ])
    }

    func testPlusIsASpaceButAnEscapedPlusIsAPlus() throws {
        XCTAssertEqual(try URLFormCodec.decode("scope=mcp+offline_access&x=a%2Bb"),
                       ["scope": "mcp offline_access", "x": "a+b"])
    }

    func testEmptyPairsAreSkippedAndANameAloneHasTheEmptyValue() throws {
        XCTAssertEqual(try URLFormCodec.decode(""), [:])
        XCTAssertEqual(try URLFormCodec.decode("a=1&&b&c="), ["a": "1", "b": "", "c": ""])
    }

    func testOnlyTheFirstEqualsSplits() throws {
        XCTAssertEqual(try URLFormCodec.decode("state=a=b=c"), ["state": "a=b=c"])
    }

    func testUTF8EscapesDecode() throws {
        XCTAssertEqual(try URLFormCodec.decode("name=%C3%A9t%C3%A9"), ["name": "été"])
    }

    func testARepeatedNameRefusesTheForm() {
        XCTAssertThrowsError(try URLFormCodec.decode("code=a&code=b")) {
            XCTAssertEqual($0 as? URLFormCodec.DecodeError, .duplicateName("code"))
        }
        XCTAssertThrowsError(try URLFormCodec.decode("code=a&co%64e=b"), "the decoded names are compared") {
            XCTAssertEqual($0 as? URLFormCodec.DecodeError, .duplicateName("code"))
        }
    }

    func testMalformedEscapesRefuseTheForm() {
        for text in ["a=%", "a=%z1", "a=%4", "a=%FF", "%zz=1"] {
            XCTAssertThrowsError(try URLFormCodec.decode(text), text) {
                XCTAssertEqual($0 as? URLFormCodec.DecodeError, .malformedEncoding, text)
            }
        }
    }

    func testABodyMustBeUTF8() throws {
        XCTAssertEqual(try URLFormCodec.decode(body: Data("a=1".utf8)), ["a": "1"])
        XCTAssertThrowsError(try URLFormCodec.decode(body: Data([0x61, 0x3D, 0xFF]))) {
            XCTAssertEqual($0 as? URLFormCodec.DecodeError, .malformedEncoding)
        }
    }

    func testEncodingLeavesOnlyUnreservedCharactersAndDecodesBack() throws {
        let value = "a b+c&d=e/é~._-"
        let encoded = URLFormCodec.encode(value)
        XCTAssertEqual(encoded, "a%20b%2Bc%26d%3De%2F%C3%A9~._-")
        XCTAssertEqual(try URLFormCodec.decode("v=\(encoded)"), ["v": value])
    }

    func testEncodeFormWritesASpaceAsPlus() {
        XCTAssertEqual(URLFormCodec.encodeForm([(name: "a b", value: "c d (e)"), (name: "u", value: "x:y+z%20")]),
                       "a+b=c+d+%28e%29&u=x%3Ay%2Bz%2520")
        XCTAssertEqual(URLFormCodec.encodeForm([]), "")
    }

    func testEncodeFormThenDecodeGivesTheFieldsBack() throws {
        let fields = [(name: "name", value: "studio (Mac mini)"), (name: "plus", value: "1+1=2 & more"),
                      (name: "é", value: "~ %20 +")]
        let decoded = try URLFormCodec.decode(URLFormCodec.encodeForm(fields))
        XCTAssertEqual(decoded, Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value) }))
    }
}
