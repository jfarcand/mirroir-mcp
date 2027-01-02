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
// ABOUTME: Tests the host cookie: the header a browser gets, the values read back, and what is refused.
// ABOUTME: Also covers a response that sets two cookies and the removal of a private file.

import XCTest
@testable import mirroir_mcp

final class HostCookieTests: XCTestCase {

    private let strict = HostCookie("mirroir-test", sameSite: .strict)

    private func request(_ cookie: String?) -> HTTPRequest {
        HTTPRequest(method: "GET", path: "/", headers: cookie.map { ["cookie": $0] } ?? [:], body: Data())
    }

    func testHeaderCarriesEveryProtection() {
        let value = HostCookie.freshValue()
        XCTAssertEqual(strict.header(value, lifetime: 60),
                       "__Host-mirroir-test=\(value); Path=/; Max-Age=60; Secure; HttpOnly; SameSite=Strict")
        XCTAssertTrue(HostCookie("a", sameSite: .lax).header(value, lifetime: 1).hasSuffix("SameSite=Lax"))
        XCTAssertTrue(strict.expired.contains("Max-Age=0;"))
    }

    func testReadsItsOwnValueAmongOthers() {
        let value = HostCookie.freshValue()
        XCTAssertEqual(strict.value(in: request("a=b; __Host-mirroir-test=\(value); c=d")), value)
    }

    func testRefusesAbsentTwiceAndMalformedValues() {
        let value = HostCookie.freshValue()
        XCTAssertNil(strict.value(in: request(nil)))
        XCTAssertNil(strict.value(in: request("mirroir-test=\(value)")), "the prefix is part of the name")
        XCTAssertNil(strict.value(in: request("__Host-mirroir-test=\(value); __Host-mirroir-test=\(value)")))
        XCTAssertNil(strict.value(in: request("__Host-mirroir-test=short")))
        XCTAssertNil(strict.value(in: request("__Host-mirroir-test=" + String(repeating: "!", count: value.count))))
    }

    /// A browser keeps the `__Host-` rule for names that start with exactly that. A sibling host can set
    /// these, and none may be taken for the real one or stand in its way.
    func testACookieThatOnlyLooksLikeItIsNotRead() {
        let (real, planted) = (HostCookie.freshValue(), HostCookie.freshValue())
        let forged = ["\u{2000}", "\u{A0}", "\u{3000}", "\u{85}", "\u{FEFF}"].map { "\($0)__Host-mirroir-test=\(planted)" }
            + ["a=1\u{37E}__Host-mirroir-test=\(planted)", "a=1\u{37E} __Host-mirroir-test=\(planted)",
               "__host-mirroir-test=\(planted)", "__Host-mirroir-test =\(planted)"]
        for cookie in forged {
            XCTAssertNil(strict.value(in: request(cookie)), cookie)
            XCTAssertEqual(strict.value(in: request(cookie + "; __Host-mirroir-test=" + real)), real, cookie)
            XCTAssertEqual(strict.value(in: request("__Host-mirroir-test=" + real + ";\t" + cookie)), real, cookie)
        }
    }

    func testFreshValuesDiffer() {
        XCTAssertNotEqual(HostCookie.freshValue(), HostCookie.freshValue())
        XCTAssertTrue(HostCookie.isWellFormed(HostCookie.freshValue()))
    }

    func testAResponseSendsEachCookieInItsOwnHeader() throws {
        var response = HTTPResponse.text(200, "ok")
        response.cookies = ["a=1; Path=/", "b=2; Path=/"]
        let text = try XCTUnwrap(String(data: response.serialized(), encoding: .utf8))
        XCTAssertTrue(text.contains("\r\nSet-Cookie: a=1; Path=/\r\nSet-Cookie: b=2; Path=/\r\n\r\nok"))
    }

    func testRemovingAPrivateFile() throws {
        let directory = NSTemporaryDirectory() + "mirroir-remove-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/state.json"
        try PrivateFile.replace(path: path, data: Data("{}".utf8))
        try PrivateFile.remove(path: path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertNoThrow(try PrivateFile.remove(path: path), "a file already gone is removed")
    }

    func testRemovingFailsWhenTheDirectoryRefuses() throws {
        let directory = NSTemporaryDirectory() + "mirroir-remove-" + UUID().uuidString
        let path = directory + "/state.json"
        try PrivateFile.replace(path: path, data: Data("{}".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
            try? FileManager.default.removeItem(atPath: directory)
        }
        XCTAssertThrowsError(try PrivateFile.remove(path: path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }
}
