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
// ABOUTME: The other end of share.sock, for the commands, the terminal and the app.
// ABOUTME: One connection per request; a watching one gives each change until it is closed.

import Foundation
import HelperLib

struct ShareSocketClient {

    /// An open `watch`, `admit` or `signIns`. `next` is called from one thread, `close` from any.
    final class Channel: @unchecked Sendable {
        // @unchecked Sendable: `reader` is used by the one thread that calls `next`.
        private let connection: LocalSocketConnection
        private var reader: ApprovalSocket.LineReader

        fileprivate init(_ connection: LocalSocketConnection) {
            self.connection = connection
            reader = ApprovalSocket.LineReader(descriptor: connection.descriptor,
                                               maxLineBytes: TimingConstants.sharingMaxReplyBytes)
        }

        /// The next reply, or nil once either end closed.
        ///
        /// - Throws: `ApprovalSocketError.malformed`, as from a serve of another version.
        func next() throws -> ShareReply? { try reader.next(ShareReply.self) }

        /// A `next` in progress returns nil, and codes this connection showed stop working.
        func close() { connection.end() }
    }

    let path: String

    init(directory: String = SharingStateFile.defaultDirectory) {
        path = ShareSocketServer.path(in: directory)
    }

    /// - Throws: `ApprovalSocketError.noServe` when no serve answers.
    func open(_ request: ShareRequest) throws -> Channel {
        let connection = LocalSocketConnection(descriptor: try ApprovalSocket.connect(to: path))
        try connection.write(request)
        return Channel(connection)
    }

    /// Ask for one answer.
    ///
    /// - Throws: `ApprovalSocketError.noAnswer` when serve accepts and then says nothing for
    ///   `sharingAnswerSeconds`, so that what waits here is never stuck with it.
    func perform(_ request: ShareRequest) throws -> ShareReply {
        let connection = LocalSocketConnection(descriptor: try ApprovalSocket.connect(to: path))
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            ApprovalSocket.setTimeout(option, on: connection.descriptor, seconds: TimingConstants.sharingAnswerSeconds)
        }
        let channel = Channel(connection)
        defer { channel.close() }
        try connection.write(request)
        guard let reply = try channel.next() else { throw ApprovalSocketError.noAnswer }
        return reply
    }
}
