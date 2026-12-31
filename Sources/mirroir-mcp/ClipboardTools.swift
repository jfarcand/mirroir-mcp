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
// ABOUTME: Registers read_clipboard: exact text off the iPhone through its clipboard, without OCR.
// ABOUTME: Parses the arguments; ClipboardReader copies on the phone and waits for Universal Clipboard.

import Foundation
import HelperLib

extension MirroirMCP {

    /// read_clipboard. `pasteboard` is the Mac's general pasteboard outside tests.
    static func registerClipboardTools(
        server: MCPServer, registry: TargetRegistry,
        pasteboard: any PasteboardAccessing = GeneralPasteboard()
    ) {
        server.registerTool(MCPToolDefinition(
            name: "read_clipboard",
            description: """
                Read exact text off the iPhone, for what OCR can misread: a code, a URL, an \
                address, a long value. Presses Cmd+C on the phone (Cmd+A first with \
                select_all: true, to copy a whole focused field) and returns the text \
                Universal Clipboard brings to this Mac. Fails when nothing arrives, instead \
                of returning what the Mac's clipboard held before. It overwrites the \
                clipboard on both the phone and the Mac. select_all leaves the field \
                selected, so a type_text right after it replaces the field's text. \
                Universal Clipboard needs Handoff on both devices; some screens (Spotlight) \
                do not send their copy to the Mac.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([
                    "select_all": .object([
                        "type": .string("boolean"),
                        "description": .string(
                            "Press Cmd+A before Cmd+C, to copy all of the focused field (default: false, "
                            + "which copies the current selection)"),
                    ]),
                    "timeout": .object([
                        "type": .string("integer"),
                        "description": .string(
                            "Most seconds to wait for the copy to reach the Mac (default: the "
                            + "waitForTimeoutSeconds setting)"),
                    ]),
                ]),
            ],
            contextualHandler: { args, context in
                let ctx: TargetContext
                switch registry.resolveForTool(args, requiring: .readClipboard) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                var selectAll = false
                if let value = args["select_all"] {
                    guard let flag = value.asBool() else { return .error("select_all must be true or false") }
                    selectAll = flag
                }
                var timeout = EnvConfig.waitForTimeoutSeconds
                if let value = args["timeout"] {
                    guard let seconds = value.asInt(), seconds >= 1 else {
                        return .error("timeout must be a whole number of seconds, at least 1")
                    }
                    timeout = seconds
                }
                let result = CallerInput.$ownProcedure.withValue(.readCopiedText) {
                    ClipboardReader.read(
                        selectAll: selectAll, timeoutSeconds: timeout, input: ctx.input,
                        pasteboard: pasteboard, isCancelled: { context.call.isCancelled })
                }
                switch result {
                case .success(let text):
                    return .text("The phone's clipboard (\(text.count) characters):\n\(text)")
                case .failure(let failure):
                    return .error(failure.message)
                }
            }
        ))
    }
}
