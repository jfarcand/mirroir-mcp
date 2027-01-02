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
// ABOUTME: Tests for `mirroir-mcp auth`: parsing, `approve`, and adding, listing and removing machine clients.
// ABOUTME: Also checks that server/discover names the client-credentials extension only when the server is built with it.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class AuthCommandTests: XCTestCase {

    private var directory = ""

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "auth-command-" + UUID().uuidString
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: directory)
    }

    // MARK: - Parsing

    func testParsing() throws {
        XCTAssertEqual(try AuthCommand.parseArguments(["client", "add", "  GitHub CI "]), .addClient(name: "GitHub CI"))
        XCTAssertEqual(try AuthCommand.parseArguments(["client", "list"]), .listClients)
        XCTAssertEqual(try AuthCommand.parseArguments(["client", "remove", "id-1"]), .removeClient(id: "id-1"))
        XCTAssertEqual(try AuthCommand.parseArguments(["list"]), .listGrants)
        XCTAssertEqual(try AuthCommand.parseArguments(["revoke", "grant-1"]), .revoke(grantID: "grant-1"))
        XCTAssertEqual(try AuthCommand.parseArguments(["revoke", "--all"]), .revoke(grantID: nil))
    }

    func testRefusals() {
        let refused: [([String], CLIArgumentError)] = [
            ([], .missingArgument("a command: approve, list, access, revoke or client", command: "auth")),
            (["--all"], .missingArgument("a command: approve, list, access, revoke or client", command: "auth")),
            (["list", "x"], .unexpectedArgument("x", command: "auth")),
            (["revoke"], .missingArgument("a grant id, or --all", command: "auth")),
            (["revoke", "--everything"], .unknownOption("--everything", command: "auth")),
            (["revoke", "a", "b"], .unexpectedArgument("b", command: "auth")),
            (["client"], .missingArgument("add, list or remove after client", command: "auth")),
            (["client", "add"], .missingArgument("a client name", command: "auth")),
            (["client", "add", "a", "b"], .unexpectedArgument("b", command: "auth")),
            (["client", "add", "--x"], .unknownOption("--x", command: "auth")),
            (["client", "list", "x"], .unexpectedArgument("x", command: "auth")),
            (["client", "remove"], .missingArgument("a client id", command: "auth")),
            (["client", "rename"], .unexpectedArgument("rename", command: "auth")),
            (["grant"], .unexpectedArgument("grant", command: "auth")),
        ]
        for (arguments, error) in refused {
            XCTAssertThrowsError(try AuthCommand.parseArguments(arguments), "\(arguments)") {
                XCTAssertEqual($0 as? CLIArgumentError, error, "\(arguments)")
            }
        }
        for name in ["", "   ", "a\u{7}b", String(repeating: "n", count: 201)] {
            XCTAssertThrowsError(try AuthCommand.parseArguments(["client", "add", name]), name.debugDescription)
        }
    }

    func testRefusedCommandLinesExitWithTheUsageCode() {
        XCTAssertEqual(AuthCommand.run(arguments: ["bogus"], directory: directory), CLIDispatch.usageExitCode)
    }

    // MARK: - Approve

    func testApproveParses() throws {
        XCTAssertEqual(try AuthCommand.parse(["approve"]), .approve)
        XCTAssertEqual(try AuthCommand.parse(["list"]), .state(.listGrants))
        XCTAssertEqual(try AuthCommand.parse(["client", "list"]), .state(.listClients))
        let refused: [([String], CLIArgumentError)] = [
            (["approve", "WDJ-BMJ"], .unexpectedArgument("WDJ-BMJ", command: "auth")),
            (["approve", "--all"], .unknownOption("--all", command: "auth")),
            ([], .missingArgument("a command: approve, list, access, revoke or client", command: "auth")),
            (["confirm"], .unexpectedArgument("confirm", command: "auth")),
        ]
        for (arguments, error) in refused {
            XCTAssertThrowsError(try AuthCommand.parse(arguments), "\(arguments)") {
                XCTAssertEqual($0 as? CLIArgumentError, error, "\(arguments)")
            }
        }
        XCTAssertTrue(AuthCommand.usage.contains("  approve  "))
    }

    func testApproveRunsAgainstTheSocketOfTheStateDirectory() {
        var asked: [String] = []
        let code = AuthCommand.run(arguments: ["approve"], directory: directory, sharing: directory + "/sharing") {
            asked += [$0, $1]
            return 7
        }
        XCTAssertEqual(code, 7, "the prompt's exit code is the command's")
        XCTAssertEqual(asked, [directory + "/approval.sock", directory + "/sharing"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory), "waiting to approve writes no state")
    }

    func testApproveWithNoServeSaysSo() throws {
        let short = try ApprovalSocketDirectory.make()
        defer { try? FileManager.default.removeItem(atPath: short) }
        XCTAssertEqual(AuthCommand.run(arguments: ["approve"], directory: short), 1)
        let path = ApprovalSocket.path(in: short)
        XCTAssertThrowsError(try ApprovalSocketClient(path: path).open()) {
            XCTAssertEqual($0.localizedDescription,
                           "No serve in public mode is running on this Mac: nothing answers at \(path).")
        }
    }

    // MARK: - Machine clients

    func testAddPrintsTheSecretOnceAndTheServerAcceptsIt() throws {
        let output = try AuthCommand.perform(.addClient(name: "GitHub CI"), directory: directory)
        func value(_ label: String) throws -> String {
            let line = try XCTUnwrap(output.split(separator: "\n").first { $0.contains(label) })
            return try XCTUnwrap(line.split(separator: " ").last.map(String.init))
        }
        let id = try value("client_id:")
        let secret = try value("client_secret:")
        let stored = try XCTUnwrap(OAuthClientStore(directory: directory).client(id: id))
        XCTAssertEqual(stored.name, "GitHub CI")
        XCTAssertEqual(stored.registration, .owner)
        XCTAssertEqual(stored.grantTypes, [.clientCredentials])
        XCTAssertTrue(OAuthSecret.matches(presented: secret, storedHash: try XCTUnwrap(stored.secretHash)))
        let file = try String(contentsOfFile: directory + "/" + OAuthStateFile.clientsFileName, encoding: .utf8)
        XCTAssertFalse(file.contains(secret))
    }

    func testListAndRemove() throws {
        XCTAssertEqual(try AuthCommand.perform(.listClients, directory: directory), "No clients.")
        _ = try AuthCommand.perform(.addClient(name: "nightly"), directory: directory)
        let id = try XCTUnwrap(OAuthClientStore(directory: directory).all().first?.clientID)
        let listing = try AuthCommand.perform(.listClients, directory: directory)
        XCTAssertTrue(listing.contains(id) && listing.contains("nightly") && listing.contains("client_credentials"))
        XCTAssertFalse(listing.contains(OAuthSecret.Kind.clientSecret.rawValue), "no secret is ever listed")
        XCTAssertTrue(try AuthCommand.perform(.removeClient(id: id), directory: directory).contains(id))
        XCTAssertThrowsError(try AuthCommand.perform(.removeClient(id: id), directory: directory)) {
            XCTAssertEqual($0 as? AuthCommand.Failure, .noSuchClient(id))
        }
        XCTAssertEqual(AuthCommand.run(arguments: ["client", "remove", id], directory: directory), 1)
        XCTAssertEqual(AuthCommand.run(arguments: ["client", "list"], directory: directory), 0)
    }

    // MARK: - Advertising the extension

    private func discoverCapabilities(_ server: MCPServer) throws -> [String: JSONValue] {
        let response = server.handleRequest(JSONRPCRequest(jsonrpc: "2.0", id: .number(1), method: "server/discover",
                                                           params: nil))
        guard case .object(let result)? = response?.result, case .object(let caps)? = result["capabilities"] else {
            throw UnexpectedShape()
        }
        return caps
    }

    func testDiscoverNamesTheClientCredentialsExtensionOnlyWhenBuiltWithIt() throws {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let plain = try discoverCapabilities(MCPServer(policy: policy, transport: .stdio))
        XCTAssertNil(plain["extensions"], "stdio and the loopback serve claim no OAuth extension")
        let oauth = try discoverCapabilities(MCPServer(policy: policy, transport: .http,
                                                       extensions: [OAuthMetadata.clientCredentialsExtension]))
        XCTAssertEqual(oauth["extensions"], .object(["io.modelcontextprotocol/oauth-client-credentials": .object([:])]))
        XCTAssertEqual(oauth["tools"], .object([:]))
    }
}

/// Thrown when a response has not the shape a test reads.
private struct UnexpectedShape: Error {}
