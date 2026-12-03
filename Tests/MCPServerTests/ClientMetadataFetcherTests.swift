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
// ABOUTME: The metadata document fetcher against a real HTTPS server on loopback: the deny list refuses it before any
// ABOUTME: connection; with the check lifted for the test, redirects, statuses, size and time limits are enforced.

import XCTest
@testable import mirroir_mcp

final class ClientMetadataFetcherTests: XCTestCase {

    private var stub: HTTPSTestStub?

    override func tearDown() {
        stub?.stop()
        stub = nil
    }

    private static let document = Data(#"{"client_id":"x","redirect_uris":["https://a.example/cb"]}"#.utf8)

    private func serve(_ handler: @escaping @Sendable (HTTPRequest) -> HTTPResponse) throws -> HTTPSTestStub {
        let started = try HTTPSTestStub(handler: handler)
        stub = started
        return started
    }

    /// A fetcher that may reach the loopback stub: the address check is
    /// lifted and the stub's CA trusted, which production never does.
    private func reaching(_ stub: HTTPSTestStub, timeout: TimeInterval = 5, maxBytes: Int = 64 * 1024)
        -> ClientMetadataFetcher {
        ClientMetadataFetcher(timeout: timeout, connectTimeout: timeout, maxBytes: maxBytes, admits: { _ in true },
                              anchors: [stub.anchor])
    }

    private func url(_ stub: HTTPSTestStub, _ path: String = "/client.json") throws -> URL {
        try XCTUnwrap(URL(string: stub.origin + path))
    }

    func testALoopbackServerIsRefusedByTheDenyListBeforeAnyConnection() throws {
        let stub = try serve { _ in .json(200, Self.document) }
        let fetcher = ClientMetadataFetcher()
        for target in [try url(stub), try XCTUnwrap(URL(string: "https://127.0.0.1:\(stub.port)/client.json")),
                       try XCTUnwrap(URL(string: "https://localhost/client.json"))] {
            guard case .refused(let reason) = fetcher.fetch(target) else {
                return XCTFail("\(target) was not refused")
            }
            XCTAssertTrue(reason.contains("not public"), reason)
        }
        XCTAssertTrue(stub.requests.isEmpty, "the deny list refuses before a connection is made")

        // The control: the same server answers once the address check is lifted.
        XCTAssertEqual(reaching(stub).fetch(try url(stub)), .document(Self.document, maxAge: nil))
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testAnAnswerFromAnAddressThatIsNotPublicIsDiscarded() throws {
        let stub = try serve { _ in .json(200, Self.document) }
        // The name resolves to a public address for the check, and the
        // connection then lands on loopback: what a DNS rebinding does.
        let rebound = ClientMetadataFetcher(timeout: 5, connectTimeout: 5, anchors: [stub.anchor],
                                            resolver: { _, _ in ["93.184.216.34"] })
        guard case .refused(let reason) = rebound.fetch(try url(stub)) else {
            return XCTFail("the answer of a loopback server was read")
        }
        XCTAssertTrue(reason.contains("not public"), reason)
    }

    func testTheDocumentAndItsMaxAgeAreRead() throws {
        let stub = try serve { _ in
            HTTPResponse(status: 200, headers: ["Content-Type": "application/json", "Cache-Control": "max-age=120"],
                         body: Self.document)
        }
        XCTAssertEqual(reaching(stub).fetch(try url(stub)), .document(Self.document, maxAge: 120))
        XCTAssertEqual(stub.requests.first?.headers["accept"], "application/json")
    }

    func testARedirectIsRefusedAndNotFollowed() throws {
        let stub = try serve { request in
            request.path == "/client.json"
                ? HTTPResponse(status: 302, headers: ["Location": "/elsewhere.json"])
                : .json(200, Self.document)
        }
        guard case .refused(let reason) = reaching(stub).fetch(try url(stub)) else { return XCTFail("followed") }
        XCTAssertTrue(reason.contains("redirect"), reason)
        XCTAssertEqual(stub.requests.map(\.path), ["/client.json"])
    }

    func testAnErrorStatusIsRefusedAndAServerErrorIsUnreachable() throws {
        let stub = try serve { request in .text(request.path == "/gone" ? 404 : 503, "no") }
        XCTAssertEqual(reaching(stub).fetch(try url(stub, "/gone")), .refused("the document host answered HTTP 404"))
        XCTAssertEqual(reaching(stub).fetch(try url(stub, "/busy")), .unreachable("the document host answered HTTP 503"))
    }

    func testAnOversizedBodyIsRefused() throws {
        let stub = try serve { _ in .json(200, Data(repeating: 0x20, count: 4_096)) }
        guard case .refused(let reason) = reaching(stub, maxBytes: 1_024).fetch(try url(stub)) else {
            return XCTFail("an oversized body was accepted")
        }
        XCTAssertTrue(reason.contains("larger than 1024 bytes"), reason)
    }

    func testASlowServerRunsOutOfTime() throws {
        let stub = try serve { _ in
            Thread.sleep(forTimeInterval: 2)
            return .json(200, Self.document)
        }
        let started = Date()
        guard case .unreachable = reaching(stub, timeout: 0.5).fetch(try url(stub)) else {
            return XCTFail("a slow server was waited for")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
    }

    func testAnUntrustedCertificateIsNotRead() throws {
        let stub = try serve { _ in .json(200, Self.document) }
        let fetcher = ClientMetadataFetcher(timeout: 5, admits: { _ in true })
        guard case .unreachable = fetcher.fetch(try url(stub)) else {
            return XCTFail("a certificate from an unknown CA was trusted")
        }
    }

    func testANonHTTPSOrUnresolvableURLIsNotFetched() throws {
        let fetcher = ClientMetadataFetcher(timeout: 3)
        XCTAssertEqual(fetcher.fetch(try XCTUnwrap(URL(string: "http://example.com/client.json"))),
                       .refused("the document URL is not https"))
        guard case .unreachable = fetcher.fetch(try XCTUnwrap(URL(string: "https://mirroir-test.invalid/client.json")))
        else { return XCTFail("a name that does not resolve was fetched") }
    }

    func testEveryAddressMustBePublic() {
        XCTAssertEqual(ClientMetadataFetcher.resolve("127.0.0.1", within: 3), ["127.0.0.1"])
        XCTAssertEqual(ClientMetadataFetcher.resolve("::ffff:10.0.0.1", within: 3)?.count, 1)
        XCTAssertEqual(AddressDenyList.isGlobal("::ffff:10.0.0.1"), false, "an IPv4-mapped address is judged by its IPv4")
        XCTAssertEqual(AddressDenyList.isGlobal("::ffff:8.8.8.8"), true)
    }
}
