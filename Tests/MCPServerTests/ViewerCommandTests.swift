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
// ABOUTME: Tests `mirroir-mcp viewer` and the menu's Watch: which page and token file they use, and the link they open.
// ABOUTME: The link is checked by the serve side, so the two ends agree.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class ViewerCommandTests: XCTestCase {

    private var directory = ""
    private var plist: String { directory + "/agent.plist" }
    private var tokenFile: String { directory + "/token" }

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "viewer-command-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        XCTAssertTrue(try ServeToken.create(path: tokenFile))
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: directory) }

    private func writeAgent(_ arguments: [String]) throws {
        try PropertyListSerialization.data(fromPropertyList: ["ProgramArguments": ["mirroir", "serve"] + arguments],
                                           format: .xml, options: 0).write(to: URL(fileURLWithPath: plist))
    }

    /// Whether the serve that reads the same token file takes the link's code.
    private func isTaken(_ link: String) throws -> Bool {
        let code = try XCTUnwrap(link.components(separatedBy: "#link=").last)
        return ViewerAccess(serveToken: try ServeToken.load(path: tokenFile), asking: SilentViewerAsker()).redeem(code) != nil
    }

    func testItOpensTheInstalledAgentsPageWithALinkServeTakes() throws {
        try writeAgent(["--viewer", "--viewer-port", "9001", "--token-file", tokenFile])
        var opened: [String] = []
        XCTAssertEqual(ViewerCommand.run(arguments: [], plistPath: plist, open: {
            opened.append($0.absoluteString)
            return true
        }), 0)
        let link = try XCTUnwrap(opened.first)
        XCTAssertTrue(link.hasPrefix("http://127.0.0.1:9001/#link="), link)
        XCTAssertTrue(try isTaken(link))
        XCTAssertEqual(ViewerCommand.run(arguments: [], plistPath: plist, open: { _ in false }), 1)
    }

    func testPrintGivesTheLinkAtTheAddressAsked() throws {
        var printed: [String] = []
        let code = ViewerCommand.run(
            arguments: ["--print", "--url", "http://localhost:8766/", "--viewer-port", "9002", "--token-file", tokenFile],
            plistPath: plist, open: { _ in XCTFail("opened"); return true }, print: { printed.append($0) })
        XCTAssertEqual(code, 0)
        XCTAssertTrue(try XCTUnwrap(printed.first).hasPrefix("http://localhost:8766/#link="))
        XCTAssertTrue(try isTaken(try XCTUnwrap(printed.first)))
    }

    func testWithoutAViewerOrATokenItFails() throws {
        XCTAssertEqual(ViewerCommand.run(arguments: [], plistPath: plist, open: { _ in true }), 1)
        XCTAssertEqual(ViewerCommand.run(arguments: ["--viewer-port", "9003", "--token-file", directory + "/none"],
                                         plistPath: plist, open: { _ in true }), 1)
        for wrong in [["--nope"], ["--viewer-port", "0"], ["--url", "ftp://x/"], ["--url", "http://x/#y"], ["--url"]] {
            XCTAssertThrowsError(try ViewerCommand.parseArguments(wrong), "\(wrong)")
        }
    }

    func testTheMenuFallsBackToThePageThatAsks() throws {
        try writeAgent(["--viewer", "--token-file", directory + "/none"])
        let page = ViewerPage.installed(plistPath: plist)
        XCTAssertEqual(page.linkOrAddress(), page.address)
        try writeAgent(["--viewer", "--token-file", tokenFile])
        XCTAssertTrue(try isTaken(ViewerPage.installed(plistPath: plist).linkOrAddress()))
    }
}
