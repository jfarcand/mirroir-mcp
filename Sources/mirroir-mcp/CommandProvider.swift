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
// ABOUTME: AI agent provider that launches a local CLI process for diagnosis.
// ABOUTME: Supports both stdin piping and ${PAYLOAD} arg substitution for CLI tools like claude/copilot.

import Foundation
import HelperLib

/// Local command-based AI agent provider.
/// Two modes depending on whether args contain `${PAYLOAD}`:
/// - **Arg substitution**: Replaces `${PAYLOAD}` in args with the JSON payload (for `claude -p`, `copilot -p`)
/// - **Stdin piping**: Pipes DiagnosticPayload JSON to stdin (for custom scripts)
struct CommandProvider: AIAgentProviding {
    let command: String
    let args: [String]
    let systemPrompt: String?

    private static var timeoutSeconds: Int { EnvConfig.commandTimeoutSeconds }
    private static let payloadPlaceholder = "${PAYLOAD}"

    func diagnose(payload: DiagnosticPayload) -> AIDiagnosis? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        guard let payloadData = try? encoder.encode(payload),
              let payloadStr = String(data: payloadData, encoding: .utf8) else {
            return nil
        }

        // Determine if args use placeholder substitution or stdin piping
        let usesPlaceholder = args.contains { $0.contains(Self.payloadPlaceholder) }

        let resolvedArgs: [String]
        if usesPlaceholder {
            // Replace ${PAYLOAD} in each arg with the actual JSON payload
            resolvedArgs = args.map { arg in
                arg.replacingOccurrences(of: Self.payloadPlaceholder, with: payloadStr)
            }
        } else {
            resolvedArgs = args
        }

        let (executable, arguments) = ChildProcess.invocation(of: command, arguments: resolvedArgs)
        // The payload goes to stdin only when no argument carries it.
        let input = usesPlaceholder ? Data() : Data(payloadStr.utf8)
        let outputData: Data
        switch ChildProcess.run(executable: executable, arguments: arguments, input: input,
                                timeoutSeconds: Self.timeoutSeconds) {
        case .cannotStart(let reason):
            fputs("Warning: AI agent command '\(command)' failed to launch: \(reason)\n", stderr)
            return nil
        case .timedOut:
            fputs("Warning: AI agent command '\(command)' timed out after \(Self.timeoutSeconds)s\n", stderr)
            return nil
        case .exited(let status, let stdout, let errors):
            guard status == 0 else {
                let stderrStr = String(decoding: errors, as: UTF8.self)
                fputs("Warning: AI agent command '\(command)' exited with status \(status): \(stderrStr.prefix(200))\n", stderr)
                return nil
            }
            outputData = stdout
        }
        guard !outputData.isEmpty else {
            fputs("Warning: AI agent command '\(command)' produced no output\n", stderr)
            return nil
        }

        return parseAIDiagnosisResponse(data: outputData, modelUsed: command)
    }
}
