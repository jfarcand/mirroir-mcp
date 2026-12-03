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
// ABOUTME: Tests for the `mirroir-mcp serve` command line and for the loop that runs tool calls one at a time.
// ABOUTME: Parsing only; the listener and the endpoint have their own suites.

import XCTest
import HelperLib
import os
@testable import mirroir_mcp

final class ServeCommandTests: XCTestCase {

    func testDefaults() throws {
        let config = try ServeCommand.parseArguments([])
        XCTAssertEqual(config.port, 8765)
        XCTAssertEqual(config.tokenFile, ServeToken.defaultPath)
        XCTAssertTrue(ServeToken.defaultPath.hasSuffix("/.mirroir-mcp/serve-token"))
        XCTAssertEqual(config.allowedOrigins, [], "no browser origin is accepted unless named")
    }

    func testTheViewerIsOffUnlessAsked() throws {
        XCTAssertNil(try ServeCommand.parseArguments([]).viewer)
        let viewer = try XCTUnwrap(try ServeCommand.parseArguments(["--viewer"]).viewer)
        XCTAssertEqual(viewer, ViewerOptions(viewerPort: 8766, vncPort: 5901, passwordFile: ViewerPassword.defaultPath))
    }

    func testViewerPortsAreParsed() throws {
        let config = try ServeCommand.parseArguments(["--viewer", "--viewer-port", "9766", "--vnc-port", "5999"])
        XCTAssertEqual(config.viewer?.viewerPort, 9766)
        XCTAssertEqual(config.viewer?.vncPort, 5999)
        XCTAssertThrowsError(try ServeCommand.parseArguments(["--vnc-port", "0"]))
        XCTAssertThrowsError(try ServeCommand.parseArguments(["--viewer-port"]))
    }

    func testAgentCallsShowAsDrivingOnlyWhileTheyRun() throws {
        let stream = FedFrameStream()
        let hub = ViewerFixtures.hub(stream: stream, caller: RecordingToolCaller())
        let seen = hub.duringAgentCall { hub.status.agentDriving }
        XCTAssertTrue(seen)
        XCTAssertFalse(hub.status.agentDriving)
        XCTAssertEqual(hub.desktopName, ViewerHub.baseName)
    }

    func testPublicModeIsOffUnlessAURLIsGiven() throws {
        XCTAssertNil(try ServeCommand.parseArguments([]).publicMode)
        XCTAssertThrowsError(try ServeCommand.parseArguments(["--public-port", "8443"])) {
            XCTAssertEqual($0 as? ServeArgumentError, .publicOptionWithoutURL("--public-port"))
        }
        XCTAssertThrowsError(try ServeCommand.parseArguments(["--tls-key", "/k.pem"]))
    }

    func testPublicModeFlagsAreParsed() throws {
        let config = try ServeCommand.parseArguments(["--public-url", "https://phone.example.com",
                                                      "--public-port", "8443", "--tls-cert", "~/c.pem",
                                                      "--tls-key", "/k.pem"])
        let publicMode = try XCTUnwrap(config.publicMode)
        XCTAssertEqual(publicMode.publicURL, try PublicURL("https://phone.example.com"))
        XCTAssertEqual(publicMode.port, 8443)
        XCTAssertEqual(publicMode.certificatePath, ("~/c.pem" as NSString).expandingTildeInPath)
        XCTAssertEqual(publicMode.keyPath, "/k.pem")
        let defaults = try XCTUnwrap(try ServeCommand.parseArguments(["--public-url", "https://a.example"]).publicMode)
        XCTAssertEqual(defaults.port, 443)
        XCTAssertTrue(defaults.certificatePath.hasSuffix("/.mirroir-mcp/tls/fullchain.pem"))
        XCTAssertTrue(defaults.keyPath.hasSuffix("/.mirroir-mcp/tls/privkey.pem"))
        XCTAssertThrowsError(try ServeCommand.parseArguments(["--public-url", "https://a.example/mcp"]))
        XCTAssertThrowsError(try ServeCommand.parseArguments(["--public-url"]))
    }

    func testPublicModeRefusesToStartWithoutAnOwnerKeyOrAServableCertificate() throws {
        let directory = NSTemporaryDirectory() + "public-prepare-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let files = try TLSTestCertificates()
        defer { files.remove() }
        try files.makeChain()
        func options(_ url: String) throws -> PublicServe.Options {
            PublicServe.Options(publicURL: try PublicURL(url), port: 443,
                                certificatePath: files.path("fullchain.pem"), keyPath: files.path("leaf.key"))
        }
        XCTAssertThrowsError(try PublicServe.prepare(try options("https://localhost"), oauthDirectory: directory,
                                                     viewer: false)) {
            XCTAssertEqual($0 as? PublicServe.SetupError, .ownerKeyMissing(directory))
        }
        try OwnerKey.store(OwnerKey.generate(), in: directory)
        XCTAssertThrowsError(try PublicServe.prepare(try options("https://phone.example.com"),
                                                     oauthDirectory: directory, viewer: false)) {
            XCTAssertEqual($0 as? TLSListener.ServeError, .doesNotCover(host: "phone.example.com"))
        }
        let prepared = try PublicServe.prepare(try options("https://localhost"), oauthDirectory: directory, viewer: true)
        XCTAssertNotNil(prepared.viewerGate)
        XCTAssertEqual(PublicServe.resources(for: try PublicURL("https://localhost"), viewer: true).map(\.scope),
                       ["mcp", "viewer"], "/mcp first: the root metadata document describes the first resource")
        XCTAssertEqual(PublicServe.resources(for: try PublicURL("https://localhost"), viewer: false).count, 1)
    }

    func testRejectsANonNumericPort() {
        for raw in ["abc", "0", "65536", "-1", "80.5"] {
            XCTAssertThrowsError(try ServeCommand.parseArguments(["--port", raw]), raw)
        }
        XCTAssertThrowsError(try ServeCommand.parseArguments(["--port", "abc"])) {
            XCTAssertEqual($0 as? CLIArgumentError, .invalidValue(
                flag: "--port", value: "abc", expected: "a port number from 1 to 65535"))
        }
        XCTAssertEqual(try ServeCommand.parseArguments(["--port", "9000"]).port, 9000)
    }

    func testRepeatedAllowOriginAccumulates() throws {
        let config = try ServeCommand.parseArguments(
            ["--allow-origin", "http://localhost:3000", "--allow-origin", "https://app.example"])
        XCTAssertEqual(config.allowedOrigins, ["http://localhost:3000", "https://app.example"])
    }

    func testTokenFileExpandsTheTilde() throws {
        let config = try ServeCommand.parseArguments(["--token-file", "~/elsewhere/token"])
        XCTAssertEqual(config.tokenFile, NSHomeDirectory() + "/elsewhere/token")
    }

    /// Over HTTP the permission file is the only way to open a tool.
    func testSkippingPermissionsIsRefused() {
        for option in PermissionPolicy.skipPermissionsOptions {
            XCTAssertThrowsError(try ServeCommand.parseArguments([option]), option) {
                XCTAssertEqual($0 as? ServeArgumentError, .skipPermissionsRefused(option))
            }
        }
    }

    func testThereIsNoOptionToBindAnotherAddress() {
        for option in ["--bind", "--host", "--address"] {
            XCTAssertThrowsError(try ServeCommand.parseArguments([option, "0.0.0.0"]), option) {
                XCTAssertEqual($0 as? CLIArgumentError, .unknownOption(option, command: "serve"))
            }
        }
    }

    // MARK: - Responder

    /// A call whose client left before its turn never reaches a tool.
    func testAnAbandonedCallIsNotRun() {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .http)
        let calls = OSAllocatedUnfairLock(initialState: 0)
        server.registerTool(MCPToolDefinition(
            name: "probe", description: "Counts its calls.",
            inputSchema: ["type": .string("object"), "properties": .object([:])],
            handler: { _ in
                calls.withLock { $0 += 1 }
                return .text("ran")
            }))
        let loop = SerialJobLoop()
        Thread { loop.run() }.start()
        let token = String(repeating: "k", count: ServeToken.minimumLength)
        let responder = ServeCommand.responder(
            for: server, endpoint: MCPHTTPEndpoint.Config(gate: AccessGate(credential: .serveToken(token)), allowedOrigins: []), on: loop)
        let request = HTTPRequest(
            method: "POST", path: "/mcp",
            headers: ["authorization": "Bearer " + token, "content-type": "application/json"],
            body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"probe","arguments":{}}}"#.utf8))

        XCTAssertNil(responder.refuse(request))
        _ = responder.respond(request, RecordingExchangeChannel(departed: true))
        XCTAssertEqual(calls.withLock { $0 }, 0, "nobody is waiting, so the phone is not touched")
        XCTAssertEqual(responder.respond(request, RecordingExchangeChannel()).whole?.status, 200)
        XCTAssertEqual(calls.withLock { $0 }, 1)

        let unauthenticated = HTTPRequest(method: "POST", path: "/mcp", headers: [:], body: Data())
        XCTAssertEqual(responder.refuse(unauthenticated)?.status, 401)
    }

    // MARK: - SerialJobLoop

    func testTheLoopRunsJobsOneAtATimeInOrderOnItsOwnThread() {
        let loop = SerialJobLoop()
        let loopThread = Thread { loop.run() }
        loopThread.start()

        let record = Recorder()
        let submitted = DispatchGroup()
        let callers = DispatchQueue(label: "serve-tests.callers", attributes: .concurrent)
        for index in 0..<8 {
            submitted.enter()
            callers.async {
                let echoed: Int? = loop.perform {
                    record.enter()
                    Thread.sleep(forTimeInterval: 0.01)
                    record.leave(on: Thread.current)
                    return index
                }
                XCTAssertEqual(echoed, index, "each caller gets its own result")
                submitted.leave()
            }
        }
        XCTAssertEqual(submitted.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(record.maxConcurrent, 1, "never two jobs at once")
        XCTAssertEqual(record.threads, [loopThread], "every job ran on the loop's thread")
        XCTAssertEqual(record.completed, 8)
    }

    func testANilResultIsReturnedAsNil() {
        let loop = SerialJobLoop()
        Thread { loop.run() }.start()
        let nothing: Int? = loop.perform { nil }
        XCTAssertNil(nothing, "a notification's absent response passes through")
    }

    /// Counts how many jobs overlap and which threads ran them.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var running = 0
        private(set) var maxConcurrent = 0
        private(set) var completed = 0
        private(set) var threads: Set<Thread> = []

        func enter() {
            lock.withLock {
                running += 1
                maxConcurrent = max(maxConcurrent, running)
            }
        }

        func leave(on thread: Thread) {
            lock.withLock {
                running -= 1
                completed += 1
                threads.insert(thread)
            }
        }
    }
}
