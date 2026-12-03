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
// ABOUTME: Tests for the viewer page's embedded files: every file on disk is served, with the type a browser requires.
// ABOUTME: The real ViewerAssets table goes through the real listener, so Host is still judged before a file is served.

import Foundation
import XCTest
import HelperLib
@testable import mirroir_mcp

final class ViewerAssetsTests: XCTestCase {

    private var http: NetworkHTTPServer?

    override func tearDown() {
        http?.stop()
        super.tearDown()
    }

    /// `Sources/mirroir-mcp/Resources/viewer`, found from this file's path.
    private var viewerDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/mirroir-mcp/Resources/viewer")
    }

    private func startHTTP() throws -> UInt16 {
        let hub = ViewerFixtures.hub(stream: FedFrameStream(), caller: RecordingToolCaller())
        let server = try ViewerService.startHTTP(
            port: 0, gate: AccessGate(credential: .serveToken(String(repeating: "ab", count: 32))), allowedOrigins: [],
            hub: hub, assets: ViewerAssets.files) { _ in }
        http = server
        return try XCTUnwrap(server.boundPort)
    }

    /// The response head and body of one GET.
    private func get(_ path: String, port: UInt16, host: String? = nil) throws -> (head: String, body: [UInt8]) {
        let client = try SocketClient(port: port)
        client.send("GET \(path) HTTP/1.1\r\nHost: \(host ?? "127.0.0.1:\(port)")\r\n\r\n")
        let head = try client.responseHead()
        let length = head.split(separator: "\r\n")
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        return (head, try client.read(length))
    }

    func testEveryFileOfThePageIsEmbeddedAndServed() throws {
        // Dot-files (a Finder .DS_Store) are not part of the page.
        let onDisk = try FileManager.default.contentsOfDirectory(atPath: viewerDirectory.path)
            .filter { !$0.hasPrefix(".") }.sorted()
        XCTAssertFalse(onDisk.isEmpty)
        let served = Set(ViewerAssets.files.keys)
        for name in onDisk where name != "index.html" {
            XCTAssertTrue(served.contains("/\(name)"), "\(name) is not in ViewerAssets.files")
        }
        XCTAssertEqual(served.count, onDisk.count, "one path per file, index.html at /")
    }

    /// The page's Resume button sends Command+4, which the server reads as Resume.
    func testThePageOffersResumeAsCommandFour() throws {
        let page = try String(contentsOf: viewerDirectory.appendingPathComponent("index.html"), encoding: .utf8)
        let script = try String(contentsOf: viewerDirectory.appendingPathComponent("app.js"), encoding: .utf8)
        XCTAssertTrue(page.contains(#"id="button-resume""#))
        XCTAssertTrue(script.contains("resume: '4'"))
        XCTAssertEqual(RFBModifierTracker.intents["4"], .resume)
    }

    func testTheRootIsThePageAsHTML() throws {
        let port = try startHTTP()
        let (head, body) = try get("/", port: port)
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 200 "), head)
        XCTAssertTrue(head.contains("Content-Type: text/html; charset=utf-8\r\n"), head)
        XCTAssertTrue(head.contains("X-Content-Type-Options: nosniff\r\n"), head)
        XCTAssertTrue(head.contains("Content-Security-Policy: \(ViewerHTTPRoutes.contentSecurityPolicy)\r\n"), head)
        XCTAssertTrue(ViewerHTTPRoutes.contentSecurityPolicy.contains("frame-ancestors 'none'"))
        XCTAssertEqual(body, try Array(Data(contentsOf: viewerDirectory.appendingPathComponent("index.html"))))
    }

    func testEveryReferencedFileIsServedWithItsType() throws {
        let port = try startHTTP()
        var referenced: Set<String> = []
        for (path, asset) in ViewerAssets.files {
            let text = String(decoding: asset.bytes, as: UTF8.self)
            referenced.formUnion(Self.references(in: text, pattern: #"(?:href|src)="([^"/:]+)""#).map { "/\($0)" })
            referenced.formUnion(Self.references(in: text, pattern: #"from '\./([^']+)'"#).map { "/\($0)" })
            if path.hasSuffix(".js") {
                XCTAssertEqual(asset.contentType, "text/javascript; charset=utf-8", path)
            }
        }
        XCTAssertTrue(referenced.isSuperset(of: ["/viewer.css", "/app.js", "/rfb-session.js"]), "\(referenced)")
        for path in referenced {
            let asset = try XCTUnwrap(ViewerAssets.files[path], "\(path) is referenced but not served")
            let (head, body) = try get(path, port: port)
            XCTAssertTrue(head.hasPrefix("HTTP/1.1 200 "), "\(path): \(head)")
            XCTAssertTrue(head.contains("Content-Type: \(asset.contentType)\r\n"), "\(path): \(head)")
            XCTAssertEqual(body, asset.bytes, path)
        }
    }

    /// Every file is named relatively, so the page also works under `/viewer/`.
    func testThePageNamesItsFilesRelatively() throws {
        let page = String(decoding: try XCTUnwrap(ViewerAssets.files["/"]).bytes, as: UTF8.self)
        XCTAssertTrue(Self.references(in: page, pattern: #"(?:href|src)="(/[^"]*)""#).isEmpty)
        let prefixed = ViewerAssets.files(under: "/viewer")
        XCTAssertEqual(prefixed.count, ViewerAssets.files.count)
        XCTAssertEqual(prefixed["/viewer/"]?.bytes, ViewerAssets.files["/"]?.bytes)
        XCTAssertEqual(prefixed["/viewer/app.js"]?.contentType, ViewerAssets.javascript)
    }

    func testAnUnknownPathIsNotFound() throws {
        let port = try startHTTP()
        XCTAssertTrue(try get("/index.htm", port: port).head.hasPrefix("HTTP/1.1 404 "))
        XCTAssertTrue(try get("/../Package.swift", port: port).head.hasPrefix("HTTP/1.1 404 "))
    }

    func testThePageIsRefusedToAnotherHost() throws {
        let port = try startHTTP()
        let (head, body) = try get("/", port: port, host: "rebound.example:\(port)")
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 403 "), head)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("<html"))
    }

    private static func references(in text: String, pattern: String) -> Set<String> {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return Set(regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        })
    }
}
