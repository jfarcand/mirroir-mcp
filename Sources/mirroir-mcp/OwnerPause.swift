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
// ABOUTME: The owner's pause: a file that, while it exists, refuses every tool that sends input to the phone.
// ABOUTME: Read on every call, set and cleared by `mirroir-mcp pause` / `resume`; read tools keep working.

import Foundation
import HelperLib

/// A pause the phone's owner sets from the Mac. Unlike the kill switches
/// (quitting iPhone Mirroring, unlocking the phone), it keeps the session:
/// the agent can still read the screen, and input resumes when the owner
/// says so. The pause is a file, so any process sets it and every server sees
/// it on its next call; `--dangerously-skip-permissions` does not lift it.
enum OwnerPause {

    /// What the pause file holds.
    struct State: Codable, Equatable {
        /// When the owner paused, ISO 8601.
        let since: String
        /// The owner's reason, shown to the agent; nil when none was given.
        let reason: String?
    }

    /// The pause file's name in the global config directory.
    static let fileName = "paused.json"

    /// Where the pause file lives.
    static var path: String { PermissionPolicy.globalConfigDir + "/" + fileName }

    /// The pause in force, or nil. A pause file that cannot be decoded still
    /// pauses: the owner meant to stop input, and a damaged file must not
    /// let it through.
    static func current(at path: String = path) -> State? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONDecoder().decode(State.self, from: data))
            ?? State(since: "an unknown time", reason: nil)
    }

    /// Write the pause file, creating its directory when needed.
    static func pause(reason: String?, at path: String = path, now: Date = Date()) throws -> State {
        let state = State(since: ISO8601DateFormatter().string(from: now), reason: reason)
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: URL(fileURLWithPath: path), options: .atomic)
        return state
    }

    /// Remove the pause file. Returns false when there was no pause.
    static func resume(at path: String = path) throws -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        try FileManager.default.removeItem(atPath: path)
        return true
    }

    /// Whether a pause stops a call to `tool`: every tool that can change the
    /// phone, including the ones driving mode checks step by step.
    static func stops(_ tool: String) -> Bool {
        !PermissionPolicy.readonlyTools.contains(tool) && !DrivingGuard.offPhoneTools.contains(tool)
    }

    /// Why a call to `tool` with `arguments` is refused while `state` is in
    /// force, or nil. Lifting a held finger (`touch` end or cancel) is never
    /// refused: a pause must not leave the button down.
    static func refusal(tool: String, arguments: [String: JSONValue] = [:], state: State?) -> String? {
        guard let state, stops(tool) else { return nil }
        if tool == "touch", let action = arguments["action"]?.asString(),
           action == "end" || action == "cancel" { return nil }
        let reason = state.reason.map { " (\"\($0)\")" } ?? ""
        return "The phone's owner paused mirroir since \(state.since)\(reason), so '\(tool)' was not "
            + "sent. Screen reads still work; input resumes when the owner runs `mirroir-mcp resume`. "
            + AgentInstruction.ownerResumes
    }

    /// Why a call checked as each of `tools` is refused while `state` is in
    /// force, or nil when none of them is stopped.
    static func refusal(tools: [String], arguments: [String: JSONValue] = [:], state: State?) -> String? {
        tools.lazy.compactMap { refusal(tool: $0, arguments: arguments, state: state) }.first
    }

    /// The line `status` adds while a pause is in force.
    static func statusLine(_ state: State) -> String {
        "Paused by the owner since \(state.since)" + (state.reason.map { " (\"\($0)\")" } ?? "")
            + ": input is refused until `mirroir-mcp resume`."
    }
}
