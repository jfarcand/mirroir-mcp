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
// ABOUTME: Asks the running agent for its check_health report over loopback MCP with the serve token, and reads it.
// ABOUTME: The agent's own grants and phone are what count: a check run from this terminal would test the terminal.

import Foundation
import HelperLib

/// The background agent's view of the phone and its grants, as the relay terminal app shows it.
enum RelayAgentHealth {

    /// What the agent answered, read into checks.
    struct Report: Equatable, Sendable {
        /// Whether the agent answered at all.
        let answered: Bool
        /// One check per line of its report.
        let checks: [RelayConsoleSnapshot.Check]
    }

    /// The name the token is known by inside the one call's environment; never set on the process.
    static let tokenVariable = "MIRROIR_RELAY_CONSOLE_AGENT_TOKEN"
    /// The longest one report may take: it captures the screen and reads a probe by OCR, and a
    /// cold text recognizer takes minutes.
    static let callTimeoutSeconds: Double = 240
    static let toolName = "check_health"
    /// The longest one phone status may take: it reads the window, nothing more.
    static let statusTimeoutSeconds: Double = 10
    static let statusToolName = "status"
    /// What stands between a status line's state and its words.
    static let statusSeparator = " — "

    /// The marks `MirroringHealth.checkHealth` starts each line with.
    static let marks: [(prefix: String, status: RelayConsoleSnapshot.Status)] = [
        ("[ok] ", .ok), ("[WARN] ", .info), ("[FAIL] ", .fail),
    ]

    /// A word in a line, and the name the check is shown under. The first match wins.
    static let names: [(word: String, name: String)] = [
        ("Accessibility", "Accessibility"),
        ("Event posting", "Event posting"),
        // The grant is there: a closed mirroring window or a sleeping display is not a pane to open.
        (CaptureHealthLine.noImage, "Screen capture"),
        ("Screen capture", "Screen Recording"),
        ("Screen Recording", "Screen Recording"),
        ("Text recognition", "Text recognition"),
        ("keyboardLayout", "Keyboard layout"),
        ("process is", "iPhone Mirroring"),
        ("connected", phoneName),
        ("paused", phoneName),
        ("window", phoneName),
        ("not running", phoneName),
    ]
    static let phoneName = "iPhone"
    static let otherName = "Agent"

    /// Ask the agent serving on `port` of this Mac, with `token`.
    static func probe(port: UInt16, token: String,
                      transport: any RemoteTransport = URLSessionRemoteTransport()) -> Report {
        call(toolName, port: port, token: token, cap: callTimeoutSeconds, transport: transport)
            .map(report(text:)) ?? unanswered
    }

    /// The phone as the agent on `port` sees it now, from its `status` tool.
    static func phone(port: UInt16, token: String,
                      transport: any RemoteTransport = URLSessionRemoteTransport()) -> RelayConsoleSnapshot.Row {
        call(statusToolName, port: port, token: token, cap: statusTimeoutSeconds, transport: transport)
            .map(phone(status:)) ?? .init(status: .wait, detail: RelayConsoleText.agentNotAnswering)
    }

    /// The text `tool` answers; nil when the agent does not.
    private static func call(_ tool: String, port: UInt16, token: String, cap: Double,
                             transport: any RemoteTransport) -> String? {
        guard let url = URL(string: "http://\(LoopbackListener.host):\(port)\(MCPHTTPEndpoint.path)") else {
            return nil
        }
        let agent = RemoteTarget(name: "agent", url: url, credential: .token(env: tokenVariable))
        let result = agent.call(tool: tool, arguments: [:], environment: [tokenVariable: token],
                                transport: CappedTransport(inner: transport, cap: cap))
        switch result {
        case .failure:
            return nil
        case .success(let fields):
            return text(of: fields)
        }
    }

    /// Whether one of the agent's macOS grants failed: what holds the Start step. A phone that is
    /// not connected does not; the panel's phone row says so.
    static func grantMissing(in report: Report) -> Bool {
        report.checks.contains { check in
            check.status == .fail && PermissionGuidance.Pane.allCases.contains { $0.title == check.name }
        }
    }

    /// The report of an agent that did not answer.
    static let unanswered = Report(answered: false, checks: [])

    /// The text of a tool result: its text content items, one after the other.
    static func text(of result: [String: JSONValue]) -> String {
        guard case .array(let items)? = result["content"] else { return "" }
        return items.compactMap { item -> String? in
            guard case .object(let fields) = item else { return nil }
            return fields["text"]?.asString()
        }.joined(separator: "\n")
    }

    /// Read a check_health report: every marked line becomes a check.
    static func report(text: String) -> Report {
        Report(answered: true, checks: text.split(separator: "\n").compactMap { check(line: String($0)) })
    }

    /// Read the first line of a status answer. A phone that is not usable says why in a few
    /// words: the title its window shows when there is one, the line's own words otherwise.
    static func phone(status: String) -> RelayConsoleSnapshot.Row {
        let line = status.prefix { $0 != "\n" }
        let hidden = line.contains(MirroringStateReading.hiddenNote)
        if line.hasPrefix(MirroringStateReading.connectedPrefix), !hidden {
            return .init(status: .ok, detail: RelayConsoleText.phoneConnected)
        }
        let words = line.range(of: statusSeparator).map { String(line[$0.upperBound...]) } ?? String(line)
        return .init(status: .info, detail: RelayConsoleText.phoneNotConnected,
                     note: hidden ? MirroringStateReading.hiddenNote : windowTitle(in: words) ?? words)
    }

    /// The first text a status line quotes from the window: its title.
    private static func windowTitle(in words: String) -> String? {
        guard let open = words.firstIndex(of: "“"), let close = words[open...].firstIndex(of: "”") else { return nil }
        return String(words[words.index(after: open)..<close])
    }

    /// One marked line as a check, or nil for a line with no mark (the summary, a blank line).
    static func check(line: String) -> RelayConsoleSnapshot.Check? {
        guard let mark = marks.first(where: { line.hasPrefix($0.prefix) }) else { return nil }
        let detail = String(line.dropFirst(mark.prefix.count))
        let name = names.first { detail.contains($0.word) }?.name ?? otherName
        // A grant that is missing opens its pane in System Settings with `o`.
        let pane = mark.status == .ok ? nil : PermissionGuidance.Pane.allCases.first { $0.title == name }
        return RelayConsoleSnapshot.Check(name: name, status: mark.status, detail: detail, fixURL: pane?.url)
    }

    /// A transport whose requests wait at most `cap` seconds, whatever the caller asks.
    struct CappedTransport: RemoteTransport {
        let inner: any RemoteTransport
        let cap: Double

        func send(_ request: RemoteRequest, timeoutSeconds: Double) -> Result<RemoteReply, RemoteTargetError> {
            inner.send(request, timeoutSeconds: min(timeoutSeconds, cap))
        }
    }
}
