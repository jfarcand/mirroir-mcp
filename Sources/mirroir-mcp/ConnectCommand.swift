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
// ABOUTME: `mirroir connect`: what an app on this Mac runs to use the iPhone through mirroir's background agent.
// ABOUTME: It speaks MCP on its stdin and stdout and passes each message to the agent, which has the macOS permissions.

import Foundation
import HelperLib

/// The subcommand that `Connect` in the menu bar app writes into Claude's, Codex's or Cursor's settings.
///
/// The app that starts it needs no macOS permission of its own, and its settings hold no token: this
/// process reads the agent's from its private file.
enum ConnectCommand {
    static let commandName = "connect"

    static let usage = """
        Usage: mirroir-mcp \(commandName)

        Serve MCP on standard input and output for an app on this Mac, through mirroir's background agent
        (the mirroir app, or `mirroir-mcp install-agent`). The app needs no macOS permission of its own.
        """

    /// Why there is no agent to pass messages to.
    enum Failure: LocalizedError, Equatable {
        case notInstalled
        case token(String)

        var errorDescription: String? {
            switch self {
            case .notInstalled: return "mirroir is not set up on this Mac: open the mirroir app."
            case .token(let problem): return "mirroir's token could not be read: \(problem)"
            }
        }
    }

    static func validate(_ arguments: [String]) throws {
        try CLIArguments.requireOnly([], in: arguments, command: commandName)
    }

    static func run(arguments: [String]) -> Int32 {
        AgentBridge(agent: { try agent(paths: .live) }).run()
        return 0
    }

    /// Where the agent installed at `paths` answers, and its token.
    static func agent(paths: InstallAgentPaths) throws -> AgentBridge.Agent {
        guard DoctorViewerCheck.agentArguments(plistPath: paths.plist) != nil else { throw Failure.notInstalled }
        let token: String
        do { token = try ServeToken.load(path: paths.tokenFile) } catch {
            throw Failure.token(error.localizedDescription)
        }
        return .init(port: RelayConsole.Dependencies.agentPort(plist: paths.plist), token: token)
    }
}
