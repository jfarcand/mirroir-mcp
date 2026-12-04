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
// ABOUTME: Runs a scene's external move picker: the scenario's command, argv split on whitespace, no shell.
// ABOUTME: One JSON object on stdin, one action on stdout; stopped when it outlasts the time it was given.

import Foundation

/// The move picker a scenario names with `decider:` (or `MIRROIR_SCENE_DECIDER`).
/// The command comes from the scenario the user wrote, never from a skill, so a
/// downloaded skill cannot make mirroir run a program.
struct CommandSceneDecider: SceneDeciding {
    let command: String
    private let argv: [String]

    /// A picker for `command`, or nil when it names no program.
    init?(command: String) {
        let words = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard !words.isEmpty else { return nil }
        self.command = command
        self.argv = words
    }

    /// The program the command runs: an absolute path, or a name looked up on `PATH`.
    var program: String { argv[0] }

    /// Whether the program can be run: an executable file at an absolute path,
    /// or a name found executable on `PATH`.
    func isRunnable(path: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> Bool {
        let fileManager = FileManager.default
        if program.contains("/") { return fileManager.isExecutableFile(atPath: program) }
        return path.split(separator: ":").contains {
            fileManager.isExecutableFile(atPath: "\($0)/\(program)")
        }
    }

    func decide(input: Data, timeoutSeconds: Int) -> SceneDecisionOutcome {
        let (executable, arguments) = ChildProcess.invocation(of: program, arguments: Array(argv.dropFirst()))
        switch ChildProcess.run(executable: executable, arguments: arguments, input: input,
                                timeoutSeconds: timeoutSeconds) {
        case .cannotStart(let reason):
            return .failed("cannot start \(program): \(reason)")
        case .timedOut:
            return .timedOut
        case .exited(let status, let stdout, let stderr):
            guard status == 0 else {
                return .failed("\(program) exited \(status): \(String(decoding: stderr, as: UTF8.self).prefix(200))")
            }
            return .answered(String(decoding: stdout, as: UTF8.self))
        }
    }
}
