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
// ABOUTME: The last thing serve's relay tunnel did, kept in a file so `relay status` and doctor can say whether it is up.
// ABOUTME: Written by `serve --relay` at every change of the tunnel; it names hosts, delays and error codes only.

import Foundation
import HelperLib

/// The tunnel's last reported state.
struct RelayTunnelState: Codable, Equatable, Sendable {

    /// What the tunnel was doing.
    enum Phase: String, Codable, Sendable {
        case connecting
        case up
        /// Down, with another attempt scheduled.
        case waiting
        /// Down while the relay's certificate does not validate; attempts go on, far apart.
        case certificateBackOff
        /// Down for good, until the operator acts.
        case stopped
    }

    let phase: Phase
    /// The line serve logged for this change.
    let detail: String
    let at: Date
    /// The process that held the tunnel.
    let pid: Int32

    static let fileName = "tunnel-state.json"

    static func path(in directory: String) -> String {
        directory + "/" + fileName
    }

    /// The phase a client status stands for.
    static func phase(of status: RelayTunnelClient.Status) -> Phase {
        switch status {
        case .connecting: return .connecting
        case .ready: return .up
        case .waiting: return .waiting
        case .certificateBackOff: return .certificateBackOff
        // The attempt that got past the certificate is still under way; its own status follows.
        case .certificateBackOffEnded: return .connecting
        case .stopped: return .stopped
        }
    }

    /// The state in `directory`, or nil when no tunnel has reported there or
    /// the file cannot be trusted or read.
    static func load(from directory: String) -> RelayTunnelState? {
        guard let text = try? PrivateFile.load(path: path(in: directory), minimumLength: 0) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(RelayTunnelState.self, from: Data(text.utf8))
    }

    /// Replace the state in `directory`, atomically, mode 0600.
    ///
    /// - Throws: whatever `PrivateFile.replace` throws.
    func save(to directory: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        try PrivateFile.replace(path: Self.path(in: directory), data: try encoder.encode(self))
    }

    /// Whether the process that wrote the state still runs. A state left by a
    /// process that is gone says what the tunnel last did, not what it does.
    var writerIsAlive: Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// One line for `relay status`.
    static func statusLine(in directory: String, now: Date) -> String {
        guard let state = load(from: directory) else {
            return "Tunnel: no report yet; `mirroir-mcp serve --relay` holds it and logs to debug.log."
        }
        return "Tunnel: " + state.summary(now: now)
    }

    /// What the state says, with its age and whether serve still runs. A certificate back-off
    /// left by a serve that is gone keeps its cause and loses the attempts nothing makes any more.
    func summary(now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(at)))
        guard !writerIsAlive else { return "\(detail) (\(seconds) s ago)" }
        let holder = "the serve that held it no longer runs"
        guard phase == .certificateBackOff else { return "\(detail) (\(seconds) s ago; \(holder))" }
        let attempts = RelayServe.certificateBackOffAttempts
        let cause = detail.hasSuffix(attempts) ? String(detail.dropLast(attempts.count)) : detail
        return "\(cause) (\(seconds) s ago; \(holder), and no attempt is made)"
    }
}
