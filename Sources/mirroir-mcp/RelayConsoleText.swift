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
// ABOUTME: Every word the relay terminal app puts on screen from Swift, and the manual steps printed without a screen.
// ABOUTME: The steps are built from the commands' own flag constants, so they name what the commands accept.

import Foundation

/// The relay terminal app's text, and the steps that do the same by hand.
enum RelayConsoleText {

    /// The relay the terminal app pairs with.
    static let defaultRelayURL = "https://relay.mirroir.dev"

    /// The setup steps, in order, as the rail names them.
    static let railLabels = ["This Mac", "Pair", "Certificate", "Start", "Connect"]

    /// What stands for the hostname the relay assigns before it is known.
    static let hostPlaceholder = "<host>"

    /// The connector address of a Mac the relay knows as `hostname`.
    static func mcpURL(hostname: String) -> String {
        "https://\(hostname)\(MCPHTTPEndpoint.path)"
    }

    /// The steps that set up the relay by hand, printed when there is no screen to draw on.
    /// `hostname` fills the address once this Mac is enrolled.
    static func manualSteps(hostname: String? = nil) -> String {
        let host = hostname ?? hostPlaceholder
        let relay = RelayCommand.commandName
        let agent = InstallAgentCommand.self
        return """
            The relay terminal app needs a terminal, and a build of mirroir-mcp that links it.
            These steps do the same:

              1. mirroir-mcp \(relay) enroll \(RelayCommand.relayOption) \(defaultRelayURL)
                 It shows a code to type on the relay's site, then the address of this Mac.
              2. mirroir-mcp \(agent.commandName) --public-url https://\(host) \(agent.relayFlag) \
            \(agent.acmeAgreeFlag) \(agent.startFlag)
                 With \(agent.acmeAgreeFlag) you agree to Let's Encrypt's terms of service.
              3. mirroir-mcp \(relay) status
              4. Add \(mcpURL(hostname: host)) as a connector in Claude or ChatGPT.
              5. mirroir-mcp \(AuthCommand.commandName) \(AuthCommand.approveVerb), and type the code \
            it shows on the connector's page.
            """
    }

    // MARK: - This Mac

    static let versionCheck = "mirroir-mcp"
    static let deviceKeyCheck = "Device key"
    static let deviceKeyReady = "the Secure Enclave can hold it"
    static let deviceKeyMissing = "this Mac has no Secure Enclave"
    static let deviceKeyFix = "The relay needs a Mac with Apple silicon or a T2 chip."
    static let installCheck = "Install"
    static let installFromNpx = "runs from the npx cache, whose path changes"
    static let installFix = "Install with Homebrew: brew install jfarcand/tap/mirroir-mcp"
    static let installStable = "a stable path the agent can run from"
    static let relayCheck = "Relay"
    static let relayNotPaired = "not paired: the next step pairs it"

    static func relayPaired(host: String) -> String { "paired as \(host)" }

    // MARK: - Pairing

    static let askingForCode = "Asking the relay for a code"

    // MARK: - Start

    static let agentInstalling = "Installing the background agent"
    static let agentStarting = "Background agent started, waiting for it to answer"
    static let agentRunning = "Background agent running"
    static let agentNotAnswering = "Background agent not answering"
    static let tunnelNoReport = "no report yet"
    static let tunnelOnline = "online"
    static let tunnelConnecting = "connecting"
    static let tunnelHolderGone = "the agent that held it no longer runs"
    static let certificateValid = "valid"
    static let certificateObtaining = "being obtained"
    static let certificateNone = "none"
    static let certificateUnreadable = "cannot be read"
    static let certificateWrongName = "names another host"
    static let certificateExpired = "expired"

    static func renewsIn(days: Int) -> String { "renews in \(days) days" }
    static func expiresIn(days: Int) -> String { "expires in \(days) days" }

    // MARK: - Panel

    static let phoneUnknown = "the agent has not answered yet"
    static let phoneConnected = "connected"
    static let phoneNotConnected = "not connected"

    static func copied(_ what: String) -> String { "Copied \(what)." }
    static let copiedCode = "the code"
    static let copiedAddress = "the connector address: paste it in Claude or ChatGPT to add this iPhone"
    static func removed(_ client: String) -> String { "Removed the access of \(client)." }
    static func refused(_ client: String) -> String { "Refused \(client)." }
    static let refuseNotSent = "The refusal could not be sent: the wait has ended. It starts again by itself."
    static let pairingStopped = "Pairing stopped."
    static let recheckToRetry = "Press r to try again."
}
