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
// ABOUTME: Registers MCP tools for AI-driven skill compilation (record_step, save_compiled).
// ABOUTME: Derives hints from the steps the AI reports; save_compiled delegates to SaveCompiledHandler.

import Foundation
import HelperLib

extension MirroirMCP {
    /// Register record_step and save_compiled on the caller's own session of
    /// `sessions`, the one get_skill marks a skill's start screen on.
    static func registerCompilationTools(
        server: MCPServer,
        registry: TargetRegistry,
        sessions: PerCaller<CompilationSession>
    ) {
        registerRecordStepTool(server: server, sessions: sessions, registry: registry)
        registerSaveCompiledTool(server: server, sessions: sessions, registry: registry)
    }

    // MARK: - record_step

    private static func registerRecordStepTool(
        server: MCPServer,
        sessions: PerCaller<CompilationSession>,
        registry: TargetRegistry
    ) {
        server.registerTool(MCPToolDefinition(
            name: "record_step",
            description: """
                Record a compiled step during AI-driven skill execution. \
                Call this right after each skill step, once the step is done, with the \
                step index, type, label, and any observed data (coordinates, timing, \
                scroll count); the screen it leaves is read as the next step's start. \
                For a tap with coordinates and no label, the screen the tap led to is \
                recorded, and replay fails the tap unless it reaches that screen. A \
                destination with too little text to recognize, or a tap that left the \
                screen unchanged, is refused. \
                The server accumulates steps for later saving via save_compiled.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([
                    "step_index": .object([
                        "type": .string("integer"),
                        "description": .string("Step index in the skill (0-based)"),
                    ]),
                    "type": .object([
                        "type": .string("string"),
                        "description": .string(
                            "Step type (tap, wait_for, launch, type, clear_field, press_key, swipe, " +
                            "scroll_to, assert_visible, assert_not_visible, home, open_url, " +
                            "shake, reset_app, set_network, screenshot, long_press, drag, " +
                            "target, measure)"),
                    ]),
                    "label": .object([
                        "type": .string("string"),
                        "description": .string(
                            "The step's value, written as the skill step's value, which replay " +
                            "rebuilds the step from: the element to tap, wait for or assert, the " +
                            "app to launch or reset, the text to type, the key to press " +
                            "(\"l+command\" with modifiers), the swipe direction, the URL, the " +
                            "network mode, `\"Element\" duration: 1000` for long_press, " +
                            "`{ from: \"A\", to: \"B\" }` for drag, `{ kind: ios, app: \"Notes\" }` " +
                            "for target, `{ tap: \"Login\", until: \"Dashboard\", max: 5, " +
                            "name: \"login_time\" }` for measure. Omit for home, shake and clear_field " +
                            "(record type_text with clear=true as clear_field, then type). " +
                            "save_compiled stores a value the skill takes from `${VAR}` as that " +
                            "placeholder, so secrets stay out of the compiled file."),
                    ]),
                    "tap_x": .object([
                        "type": .string("number"),
                        "description": .string("Tap X coordinate from describe_screen. Optional."),
                    ]),
                    "tap_y": .object([
                        "type": .string("number"),
                        "description": .string("Tap Y coordinate from describe_screen. Optional."),
                    ]),
                    "match_strategy": .object([
                        "type": .string("string"),
                        "description": .string("How the element was matched (exact, contains, etc.). Optional."),
                    ]),
                    "elapsed_ms": .object([
                        "type": .string("integer"),
                        "description": .string("Time waited in milliseconds before an assert_visible / assert_not_visible passed. Optional."),
                    ]),
                    "scroll_count": .object([
                        "type": .string("integer"),
                        "description": .string("Number of scrolls performed (for scroll_to). Optional."),
                    ]),
                    "scroll_direction": .object([
                        "type": .string("string"),
                        "description": .string(
                            "Where the scrolled-to content was: down, up, left, right (for scroll_to). "
                            + "Optional; default down."),
                    ]),
                ]),
                "required": .array([.string("step_index"), .string("type")]),
            ],
            handler: { args in
                RecordStepHandler.handle(args: args, session: sessions.current, target: registry.activeTarget)
            }
        ))
    }

    // MARK: - save_compiled

    /// The target's current screen, from one local OCR call: its fingerprint and
    /// its elements. Always OCR: it is bookkeeping, not a description the client
    /// asked for, so it never spends a vision call.
    static func captureScreen(target: any Target) -> CompiledScreenRead? {
        guard let screen = target.ocrDescriber.describe() else { return nil }
        return CompiledScreenRead(
            fingerprint: StructuralFingerprint.buildScreenFingerprint(
                elements: screen.elements, icons: screen.icons),
            elements: screen.elements)
    }

    private static func registerSaveCompiledTool(
        server: MCPServer,
        sessions: PerCaller<CompilationSession>,
        registry: TargetRegistry
    ) {
        server.registerTool(MCPToolDefinition(
            name: "save_compiled",
            description: """
                Save the accumulated compiled steps as a .compiled.json file next to \
                the source skill file. Call this after all record_step calls are done. \
                The file fingerprints the screen get_skill saw before step 1, so call \
                get_skill before running the first step. With emit=true, the same walk \
                is also written as a runnable .mirroir/apps/<app>/ iOS scenario in the \
                consumer repo; its app is the one the skill's opening launch: names. \
                Clears the compilation session afterward.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([
                    "skill_name": .object([
                        "type": .string("string"),
                        "description": .string(
                            "Skill name or path to resolve (e.g. 'check-about' or 'apps/settings/check-about')"),
                    ]),
                    "emit": .object([
                        "type": .string("boolean"),
                        "description": .string(
                            "When true, also write the compiled walk into the consumer repo as a " +
                            ".mirroir/apps/<app>/scenarios/<skill>.ios.yaml scenario (target: " +
                            "{ kind: ios }, reset_app then launch of the app the skill launches, " +
                            "a wait_for on each screen a tap reaches), plus SAMPLE.md, the " +
                            "mirroir.yaml plan entry and drift defaults. The skill must open " +
                            "with launch: (after any target: / reset_app:). No .compiled.json " +
                            "is written into .mirroir/: the runner replays the scenario live. " +
                            "A walk the scenario cannot carry is refused by step."),
                    ]),
                    "output_dir": .object([
                        "type": .string("string"),
                        "description": .string(
                            "Consumer repo root the emit=true tree is written under " +
                            "(<output_dir>/.mirroir/apps/<app>/). Defaults to walking up from " +
                            "the working directory; emitting into ~/.mirroir is refused."),
                    ]),
                ]),
                "required": .array([.string("skill_name")]),
            ],
            handler: { args in
                if let refusal = MirroirRootLocator.remoteRefusal(
                    explicitDir: args["output_dir"]?.asString(), transport: server.transport) {
                    return .error(refusal)
                }
                return SaveCompiledHandler.handle(
                    args: args, session: sessions.current, target: registry.activeTarget)
            }
        ))
    }

    /// Mark on `session` the screen `skillPath` starts from, read by local OCR on
    /// `target`, when get_skill serves it before any step is recorded. A kind:game
    /// skill is never compiled, so it needs none.
    static func markSkillStart(
        skillPath: String, content: String, session: CompilationSession, target: any Target
    ) {
        guard !SkillParser.isGame(content: content) else { return }
        session.markStart(skillPath: skillPath) {
            captureScreen(target: target)
        }
    }
}
