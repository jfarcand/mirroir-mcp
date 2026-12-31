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
// ABOUTME: A server two OAuth clients reach through the HTTP endpoint, for tests of what one client leaves another.
// ABOUTME: Each call names its bearer, so its caller is the one the listener verified and not one the test sets.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

/// A stand-in for the token store, which is the authorization boundary: two
/// fixed access tokens, each of its own grant, so two clients can be told
/// apart without an authorization server.
final class TwoGrantVerifier: AccessTokenVerifying, @unchecked Sendable {
    let grants: [String: AccessGrantSummary]
    private let lock = NSLock()
    private var given: [String: CallerRules] = [:]

    /// Give the grant `id` other rules than everything.
    func setRules(_ rules: CallerRules, for id: String) { lock.withLock { given[id] = rules } }
    func rules(for grantID: String) -> CallerRules { lock.withLock { given[grantID] ?? .everything } }

    init(_ grants: [String: AccessGrantSummary]) { self.grants = grants }

    func verify(bearer: String, for resource: ResourceIdentifier) -> TokenVerdict {
        guard let grant = grants[bearer], grant.resource == resource else { return .invalid }
        return .valid(grant)
    }

    func onRevoke(_ hook: @escaping @Sendable (String) -> Void) {}
}

/// The server under test and one `call` per tool call; its subclasses hold the tests.
class TwoClientServerCase: XCTestCase {

    let alice = "mirroir_at_" + String(repeating: "Aa-_", count: 11)
    let bob = "mirroir_at_" + String(repeating: "Bb-_", count: 11)

    private(set) var input: StubInput!
    private(set) var server: MCPServer!
    private(set) var registry: TargetRegistry!
    private(set) var describer: StubDescriber!
    private(set) var verifier: TwoGrantVerifier!
    var config: MCPHTTPEndpoint.Config!

    override func setUpWithError() throws {
        try super.setUpWithError()
        input = StubInput()
        describer = StubDescriber()
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Search", tapX: 200, tapY: 840, confidence: 0.99)],
            screenshotBase64: "")
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        server = MCPServer(policy: policy, transport: .http)
        registry = makeRegistry(input: input, describer: describer)
        MirroirMCP.registerTools(server: server, registry: registry, policy: policy)

        let resource = try XCTUnwrap(ResourceIdentifier("https://phone.example.com/mcp"))
        func grant(_ id: String) -> AccessGrantSummary {
            AccessGrantSummary(grantID: id, clientID: "https://client.example/\(id)", scope: ["mcp"],
                               resource: resource, expiresAt: Date(timeIntervalSince1970: 2_000_000_000))
        }
        verifier = TwoGrantVerifier([alice: grant("grant-alice"), bob: grant("grant-bob")])
        config = MCPHTTPEndpoint.Config(
            gate: AccessGate(credential: .oauth(
                verifier: verifier,
                resource: resource,
                metadataURL: try XCTUnwrap(URL(
                    string: "https://phone.example.com/.well-known/oauth-protected-resource/mcp")),
                scope: "mcp")),
            allowedOrigins: [])
    }

    /// One tool call sent with `bearer` through the endpoint; the text of its reply.
    func call(_ tool: String, _ arguments: [String: JSONValue], bearer: String) throws -> String {
        let rpc: JSONValue = .object([
            "jsonrpc": .string("2.0"), "id": .number(1), "method": .string("tools/call"),
            "params": .object(["name": .string(tool), "arguments": .object(arguments)]),
        ])
        let request = HTTPRequest(
            method: "POST", path: "/mcp",
            headers: ["authorization": "Bearer " + bearer, "content-type": "application/json"],
            body: try JSONEncoder().encode(rpc))
        let reply = MCPHTTPEndpoint.respond(to: request, config: config, channel: RecordingExchangeChannel()) {
            rpc, call in self.server.handleRequest(rpc, call: call)
        }
        let response = try XCTUnwrap(reply.whole, "expected one whole response")
        XCTAssertEqual(response.status, 200, String(decoding: response.body, as: UTF8.self))
        let decoded = try JSONDecoder().decode(JSONValue.self, from: response.body)
        guard case .object(let envelope) = decoded, case .object(let result)? = envelope["result"],
              case .array(let content)? = result["content"] else {
            return ""
        }
        return content.compactMap { item -> String? in
            guard case .object(let fields) = item, case .string(let text)? = fields["text"] else { return nil }
            return text
        }.joined(separator: "\n")
    }

    /// The targets of the server under test: one iPhone, unless a class needs more.
    func makeRegistry(input: StubInput, describer: StubDescriber) -> TargetRegistry {
        makeTestRegistry(bridge: StubBridge(), input: input, describer: describer)
    }
}
