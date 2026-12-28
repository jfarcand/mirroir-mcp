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
    }

    func testAShortcutSentWithMoreIsAlsoCheckedAsTheToolCalled() {
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("press_key", arguments: pressKey("3", ["shift", "command"])),
                       ["press_key", "spotlight"])
        let withAnotherKey: [String: JSONValue] = ["keys": .array([.string("command"), .string("1"), .string("w")])]
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("hold_keys", arguments: withAnotherKey),
                       ["hold_keys", "press_home"])
        let withADrag: [String: JSONValue] = [
            "keys": .array([.string("command"), .string("1")]),
            "drag": .object(["from_x": .number(10), "from_y": .number(10), "to_x": .number(90), "to_y": .number(90)]),
        ]
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("hold_keys", arguments: withADrag),
                       ["hold_keys", "press_home"])
    }

    func testACallerAllowedOnlyPressHomeHoldsNoOtherKeyWithIt() {
        let input = StubInput()
        let policy = PermissionPolicy(skipPermissions: false, config: PermissionConfig(allow: ["press_home"]))
        let server = MCPServer(policy: policy, transport: .stdio)
        MirroirMCP.registerHoldKeysTools(server: server, registry: makeTestRegistry(bridge: StubBridge(), input: input),
                                         policy: policy)
        func hold(_ keys: [String]) -> (text: String, isError: Bool) {
            let request = JSONRPCRequest(
                jsonrpc: "2.0", id: .number(1), method: "tools/call",
                params: .object(["name": .string("hold_keys"),
                                 "arguments": .object(["keys": .array(keys.map { .string($0) })])]))
            guard let response = server.handleRequest(request), case .object(let result) = response.result,
                  case .array(let content) = result["content"], case .object(let first) = content.first,
                  case .string(let text) = first["text"] else { return ("", false) }
            if case .bool(let isError) = result["isError"] { return (text, isError) }
            return (text, false)
        }
        let refused = hold(["command", "1", "w"])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("'hold_keys'"), refused.text)
        XCTAssertTrue(input.holdKeysCalls.isEmpty, "no key was held")
        XCTAssertFalse(hold(["command", "1"]).isError, "the shortcut alone is press_home's work")
        XCTAssertEqual(input.holdKeysCalls.count, 1)
    }

    func testACharacterOnAShortcutKeyIsTheSameShortcut() {
        // "!" sits on the key of "1": press_key posts that key with Command, which is Home.
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("press_key", arguments: pressKey("!", ["command"])),
                       ["press_home"])
        XCTAssertEqual(MirroringShortcutKeys.checkedTools("press_key", arguments: pressKey("#", ["command"])),
                       ["spotlight"])
        XCTAssertEqual(InlineStepRunner.checkedTools(of: .pressKey(keyName: "@", modifiers: ["command"])),
                       ["press_app_switcher"])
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
        XCTAssertEqual(InlineStepRunner.checkedTools(of: .pressKey(keyName: "3", modifiers: ["command"])), ["spotlight"])
        XCTAssertEqual(InlineStepRunner.checkedTools(of: .pressKey(keyName: "3", modifiers: ["command", "shift"])),
                       ["press_key", "spotlight"])
        XCTAssertEqual(InlineStepRunner.checkedTools(
            of: .expectChange(action: .pressKey(keyName: "1", modifiers: ["option", "command"]))),
                       ["press_key", "press_home"])
        XCTAssertEqual(InlineStepRunner.checkedTools(of: .tap(label: "Next")), ["tap"])
    }

    func testARunStepsShortcutWithAnotherModifierNeedsPressKeyToo() {
        let onlyHome = PermissionPolicy(skipPermissions: false, config: PermissionConfig(allow: ["press_home"]))
        XCTAssertNil(InlineStepRunner.denial(for: .pressKey(keyName: "1", modifiers: ["command"]), policy: onlyHome))
        let denial = InlineStepRunner.denial(for: .pressKey(keyName: "1", modifiers: ["command", "shift"]),
                                             policy: onlyHome)
        XCTAssertTrue(denial?.contains("'press_key'") ?? false, denial ?? "not refused")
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
