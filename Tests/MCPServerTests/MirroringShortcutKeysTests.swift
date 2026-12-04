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
// ABOUTME: Tests that press_key sending Cmd+1/2/3 is checked as press_home, press_app_switcher or spotlight.
// ABOUTME: A caller allowed press_key alone is refused those shortcuts and still presses other keys.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class MirroringShortcutKeysTests: XCTestCase {

    private func pressKey(_ key: String, _ modifiers: [String]) -> [String: JSONValue] {
        ["key": .string(key), "modifiers": .array(modifiers.map { .string($0) })]
    }

    func testEachShortcutIsCheckedAsTheToolItReplaces() {
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("press_key", arguments: pressKey("1", ["command"])), ["press_home"])
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("press_key", arguments: pressKey("2", ["Command"])),
                       ["press_app_switcher"])
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("press_key", arguments: pressKey("3", ["shift", "command"])),
                       ["spotlight"])
    }

    func testOtherKeysStayPressKey() {
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("press_key", arguments: pressKey("3", [])), ["press_key"])
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("press_key", arguments: pressKey("4", ["command"])), ["press_key"])
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("press_key", arguments: pressKey("return", ["command"])),
                       ["press_key"])
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("type_text", arguments: pressKey("3", ["command"])),
                       ["type_text"])
    }

    func testHoldingCommandWithDigitsIsCheckedAsEachShortcut() {
        let hold: [String: JSONValue] = ["keys": .array([.string("command"), .string("1"), .string("3")])]
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("hold_keys", arguments: hold), ["press_home", "spotlight"])
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("hold_keys", arguments: ["keys": .array([.string("3")])]),
                       ["hold_keys"])
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("hold_keys", arguments: ["keys": .array([.string("w")])]),
                       ["hold_keys"])
    }

    func testARunStepsPressKeyStepIsCheckedAsTheShortcut() {
        XCTAssertEqual(InlineStepRunner.toolName(of: .pressKey(keyName: "3", modifiers: ["command"])), "spotlight")
        XCTAssertEqual(InlineStepRunner.toolName(of: .pressKey(keyName: "return", modifiers: [])), "press_key")
    }

    func testACallerAllowedOnlyPressKeyCannotOpenSpotlightByKey() {
        let input = StubInput()
        let policy = PermissionPolicy(skipPermissions: false, config: PermissionConfig(allow: ["press_key"]))
        let server = MCPServer(policy: policy, transport: .stdio)
        MirroirMCP.registerPressKeyTool(server: server, registry: makeTestRegistry(bridge: StubBridge(), input: input),
                                        policy: policy)
        func call(_ arguments: [String: JSONValue]) -> (text: String, isError: Bool) {
            let request = JSONRPCRequest(
                jsonrpc: "2.0", id: .number(1), method: "tools/call",
                params: .object(["name": .string("press_key"), "arguments": .object(arguments)]))
            guard let response = server.handleRequest(request), case .object(let result) = response.result,
                  case .array(let content) = result["content"], case .object(let first) = content.first,
                  case .string(let text) = first["text"] else { return ("", false) }
            if case .bool(let isError) = result["isError"] { return (text, isError) }
            return (text, false)
        }
        let refused = call(pressKey("3", ["command"]))
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("'spotlight'"), refused.text)
        XCTAssertTrue(input.keyboardLog.isEmpty, "nothing reached the keyboard")
        XCTAssertFalse(call(pressKey("return", [])).isError, "other keys still go through")
    }
}
