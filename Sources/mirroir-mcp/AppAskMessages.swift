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
// ABOUTME: What a mirroir server and the menu bar app say to each other when the owner must be asked about an iPhone app.
// ABOUTME: One JSON line with the question, one with the answer; a connection that ends without one is a refusal.

import HelperLib

/// The ask socket's path and its two messages. Fields a side does not know are ignored.
enum AppAsk {
    private static let directoryName = "ask"
    private static let fileName = "app.sock"
    /// A longer line ends the reading.
    static let maxLineBytes = 4_096

    /// The menu bar app's socket, in a directory of its own that only its user can open.
    static var path: String { [PermissionPolicy.globalConfigDir, directoryName, fileName].joined(separator: "/") }

    /// The server's line.
    struct Question: Codable, Equatable, Sendable {
        let app: String
        /// What the agent's program calls itself; nil when it gave no name.
        let client: String?
        /// How long the server waits. It ends the connection then, and the window closes.
        let seconds: Int
    }

    enum Answer: String, Codable, Sendable { case once, session, refused }

    /// The app's line.
    struct Reply: Codable, Equatable, Sendable { let answer: Answer }
}
