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
// ABOUTME: CLI commands `pause` and `resume`: the owner stops and restarts input to the phone.
// ABOUTME: They write and remove OwnerPause's file, which every running server reads on each call.

import Foundation

/// `mirroir-mcp pause [--reason <text>]` and `mirroir-mcp resume`.
enum PauseCommand {

    /// The word that pauses.
    static let pauseName = "pause"
    /// The word that resumes.
    static let resumeName = "resume"
    /// The option that carries the owner's reason.
    static let reasonOption = "--reason"

    static var pauseUsage: String {
        """
            Usage: mirroir-mcp \(pauseName) [\(reasonOption) <text>]

            Stops every tool that sends input to the iPhone, in every running mirroir
            server, until `mirroir-mcp \(resumeName)`. The session stays connected and
            screen reads keep working; the agent is told the owner paused it, with
            the reason when one is given. A server started with permissions skipped
            is paused too. Work already running (run_steps, an exploration, and the
            test, compile and record commands) stops at its next input.
            """
    }

    static var resumeUsage: String {
        """
            Usage: mirroir-mcp \(resumeName)

            Lifts the pause `mirroir-mcp \(pauseName)` set, so input reaches the iPhone again.
            """
    }

    /// The reason from a `pause` command line, nil when none was given.
    ///
    /// - Throws: `CLIArgumentError` for an unknown argument or an empty reason.
    static func parsePause(_ args: [String]) throws -> String? {
        guard let first = args.first else { return nil }
        guard first == reasonOption else { throw CLIArguments.unrecognized(first, command: pauseName) }
        guard args.count >= 2 else { throw CLIArgumentError.missingValue(flag: reasonOption) }
        if args.count > 2 { throw CLIArguments.unrecognized(args[2], command: pauseName) }
        let reason = args[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else {
            throw CLIArgumentError.invalidValue(flag: reasonOption, value: args[1], expected: "some text")
        }
        return reason
    }

    /// Validate a `resume` command line, which takes no arguments.
    static func validateResume(_ args: [String]) throws {
        try CLIArguments.requireOnly([], in: args, command: resumeName)
    }

    /// Pause input. Returns 0, 1 when the pause file cannot be written, or the
    /// usage exit code for a refused command line.
    static func runPause(arguments: [String], path: String = OwnerPause.path) -> Int32 {
        let reason: String?
        do {
            reason = try parsePause(arguments)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }
        do {
            let state = try OwnerPause.pause(reason: reason, at: path)
            print("Paused: input to the iPhone is refused until `mirroir-mcp \(resumeName)` "
                + "(since \(state.since)).")
            return 0
        } catch {
            fputs("Error: cannot write \(path): \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    /// Resume input. Returns 0 (also when nothing was paused), 1 when the
    /// pause file cannot be removed, or the usage exit code.
    static func runResume(arguments: [String], path: String = OwnerPause.path) -> Int32 {
        do {
            try validateResume(arguments)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }
        do {
            print(try OwnerPause.resume(at: path)
                ? "Resumed: input reaches the iPhone again."
                : "Nothing was paused.")
            return 0
        } catch {
            fputs("Error: cannot remove \(path): \(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}
