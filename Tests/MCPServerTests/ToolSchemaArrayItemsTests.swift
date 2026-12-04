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
// ABOUTME: Tests that every array in a tool's inputSchema declares its element type with `items`.
// ABOUTME: The Gemini API rejects a whole request when one function declaration has an array without it.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class ToolSchemaArrayItemsTests: XCTestCase {

    /// The `inputSchema` of every registered tool, by tool name.
    static func registeredSchemas() -> [String: JSONValue] {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        MirroirMCP.registerTools(
            server: server, registry: makeTestRegistry(bridge: StubBridge(), input: StubInput()),
            policy: policy)
        let request = JSONRPCRequest(jsonrpc: "2.0", id: .number(1), method: "tools/list", params: nil)
        guard case .object(let result)? = server.handleRequest(request)?.result,
              case .array(let tools)? = result["tools"] else { return [:] }
        var schemas: [String: JSONValue] = [:]
        for case .object(let tool) in tools {
            guard case .string(let name)? = tool["name"], let schema = tool["inputSchema"] else { continue }
            schemas[name] = schema
        }
        return schemas
    }

    /// Walks a schema and everything nested in it, sorting each array it meets
    /// by whether it declares `items`. `path` names the schema being visited.
    static func collectArrays(
        in schema: JSONValue, path: String, declared: inout [String], undeclared: inout [String]
    ) {
        switch schema {
        case .object(let members):
            if members["type"] == .string("array") {
                if case .object? = members["items"] {
                    declared.append(path)
                } else {
                    undeclared.append(path)
                }
            }
            for (key, value) in members {
                collectArrays(in: value, path: "\(path).\(key)", declared: &declared, undeclared: &undeclared)
            }
        case .array(let elements):
            for (offset, element) in elements.enumerated() {
                collectArrays(
                    in: element, path: "\(path)[\(offset)]", declared: &declared, undeclared: &undeclared)
            }
        default:
            break
        }
    }

    func testEveryArrayParameterDeclaresItsItems() {
        let schemas = Self.registeredSchemas()
        XCTAssertFalse(schemas.isEmpty, "no tool was registered, so nothing was checked")

        var declared: [String] = []
        var undeclared: [String] = []
        for (name, schema) in schemas {
            Self.collectArrays(in: schema, path: name, declared: &declared, undeclared: &undeclared)
        }

        XCTAssertTrue(
            declared.contains("run_steps.properties.steps"),
            "the walk did not reach run_steps.steps, so it is not visiting array parameters")
        XCTAssertEqual(
            undeclared.sorted(), [],
            "array parameters without `items`; the Gemini API rejects every request that lists them")
    }
}
