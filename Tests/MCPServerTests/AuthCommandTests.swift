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
// ABOUTME: Tests for `mirroir-mcp auth`: parsing, the owner key, and adding, listing and removing machine clients.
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
        XCTAssertEqual(try AuthCommand.parseArguments(["owner-key"]), .ownerKey(rotate: false))
        XCTAssertEqual(try AuthCommand.parseArguments(["owner-key", "--rotate"]), .ownerKey(rotate: true))
        XCTAssertEqual(try AuthCommand.parseArguments(["client", "add", "  GitHub CI "]), .addClient(name: "GitHub CI"))
        XCTAssertEqual(try AuthCommand.parseArguments(["client", "list"]), .listClients)
        XCTAssertEqual(try AuthCommand.parseArguments(["client", "remove", "id-1"]), .removeClient(id: "id-1"))
        XCTAssertEqual(try AuthCommand.parseArguments(["list"]), .listGrants)
        XCTAssertEqual(try AuthCommand.parseArguments(["revoke", "grant-1"]), .revoke(grantID: "grant-1"))
        XCTAssertEqual(try AuthCommand.parseArguments(["revoke", "--all"]), .revoke(grantID: nil))
    }

    func testRefusals() {
        let refused: [([String], CLIArgumentError)] = [
            ([], .missingArgument("a command: owner-key, list, revoke or client", command: "auth")),
            (["--rotate"], .missingArgument("a command: owner-key, list, revoke or client", command: "auth")),
            (["--all"], .missingArgument("a command: owner-key, list, revoke or client", command: "auth")),
            (["list", "x"], .unexpectedArgument("x", command: "auth")),
            (["revoke"], .missingArgument("a grant id, or --all", command: "auth")),
            (["revoke", "--everything"], .unknownOption("--everything", command: "auth")),
            (["revoke", "a", "b"], .unexpectedArgument("b", command: "auth")),
            (["owner-key", "--rotat"], .unknownOption("--rotat", command: "auth")),
            (["owner-key", "extra"], .unexpectedArgument("extra", command: "auth")),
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

    // MARK: - Owner key

    func testTheOwnerKeyIsPrintedOnceAndOnlyItsHashKept() throws {
        let output = try AuthCommand.perform(.ownerKey(rotate: false), directory: directory)
        let key = try XCTUnwrap(output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.split(separator: "-").count == 7 })
        XCTAssertTrue(OwnerKey.matches(typed: key, storedHash: try OwnerKey.storedHash(in: directory)))
        XCTAssertThrowsError(try AuthCommand.perform(.ownerKey(rotate: false), directory: directory)) {
            XCTAssertEqual($0 as? AuthCommand.Failure, .ownerKeyExists)
        }
        XCTAssertEqual(AuthCommand.run(arguments: ["owner-key"], directory: directory), 1,
                       "an existing key is never replaced by accident")
    }

    func testRotationReplacesTheKey() throws {
        _ = try AuthCommand.perform(.ownerKey(rotate: false), directory: directory)
        let before = try OwnerKey.storedHash(in: directory)
        let output = try AuthCommand.perform(.ownerKey(rotate: true), directory: directory)
        XCTAssertNotEqual(try OwnerKey.storedHash(in: directory), before)
        XCTAssertTrue(output.contains("The old key no longer works."))
        XCTAssertEqual(AuthCommand.run(arguments: ["owner-key", "--rotate"], directory: directory), 0)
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
