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
// ABOUTME: The argument shapes the coordinate input tools share: cursor_mode, and the from/to points of swipe and drag.
// ABOUTME: Schema fragments and their readers; the tools in InputTools and TapTools register with them.

import Foundation
import HelperLib

extension MirroirMCP {
    /// Schema fragment for the optional cursor_mode parameter on coordinate tools.
    static let cursorModeSchema: JSONValue = .object([
        "type": .string("string"),
        "enum": .array([.string("direct"), .string("preserving")]),
        "description": .string(
            "Cursor management: 'direct' leaves cursor at target, "
            + "'preserving' restores cursor to its original position after the operation. "
            + "Defaults to 'direct' for iPhone Mirroring, 'preserving' for generic windows."),
    ])

    /// Result of parsing cursor_mode: a valid mode (or nil for default) vs an error message.
    enum CursorModeResult {
        case ok(CursorMode?)
        case invalid(String)

        /// The error reply for an unrecognized value; nil for a valid or absent one.
        var refusal: MCPToolResult? {
            if case .invalid(let message) = self { return .error(message) }
            return nil
        }

        /// The mode asked for; nil for the target's default (or an invalid value).
        var mode: CursorMode? {
            if case .ok(let mode) = self { return mode }
            return nil
        }
    }

    /// Schema of the start and end points `swipe` and `drag` take.
    static let fromToProperties: [String: JSONValue] = [
        "from_x": .object([
            "type": .string("number"),
            "description": .string("Start X coordinate"),
        ]),
        "from_y": .object([
            "type": .string("number"),
            "description": .string("Start Y coordinate"),
        ]),
        "to_x": .object([
            "type": .string("number"),
            "description": .string("End X coordinate"),
        ]),
        "to_y": .object([
            "type": .string("number"),
            "description": .string("End Y coordinate"),
        ]),
    ]

    /// The required names among `fromToProperties`.
    static let fromToRequired: JSONValue = .array([
        .string("from_x"), .string("from_y"), .string("to_x"), .string("to_y"),
    ])

    /// The start and end points of a `swipe` or `drag`, or the error reply
    /// naming the four numbers when one is missing.
    static func parseFromTo(
        _ args: [String: JSONValue]
    ) -> Result<(fromX: Double, fromY: Double, toX: Double, toY: Double), FromToRefusal> {
        guard let fromX = args["from_x"]?.asNumber(), let fromY = args["from_y"]?.asNumber(),
              let toX = args["to_x"]?.asNumber(), let toY = args["to_y"]?.asNumber() else {
            return .failure(FromToRefusal())
        }
        return .success((fromX, fromY, toX, toY))
    }

    /// A `swipe` or `drag` call missing one of its four coordinates.
    struct FromToRefusal: Error, Equatable {
        let message = "Missing required parameters: from_x, from_y, to_x, to_y (numbers)"
    }

    /// Parse an optional cursor_mode string from tool args into a CursorMode.
    /// Returns `.ok(nil)` when absent, `.ok(mode)` for valid values,
    /// or `.invalid(message)` for unrecognized values.
    static func parseCursorMode(_ args: [String: JSONValue]) -> CursorModeResult {
        guard let value = args["cursor_mode"]?.asString() else { return .ok(nil) }
        switch value {
        case "direct": return .ok(.direct)
        case "preserving": return .ok(.preserving)
        default:
            return .invalid("Invalid cursor_mode '\(value)'. Must be 'direct' or 'preserving'.")
        }
    }
}
