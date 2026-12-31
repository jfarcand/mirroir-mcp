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
// ABOUTME: Passes MCP between a client on stdin and stdout and the background agent's HTTP endpoint on this Mac.
// ABOUTME: One message at a time, in order; a cancel closes the request it names, which is how the endpoint hears of it.

import Foundation
import HelperLib
import os

/// Forwards a stdio client's messages to mirroir's agent, and its answers back.
final class AgentBridge: Sendable {

    /// An agent on this Mac.
    struct Agent: Equatable, Sendable {
        let port: UInt16
        let token: String
    }

    /// How long a message waits for an agent that is starting, as it is just after login.
    static let startWaitSeconds: TimeInterval = 20
    static let retryNanoseconds: UInt64 = 500_000_000
    /// The longest silence of one call: exploring an app takes a long time and may say nothing meanwhile.
    static let callTimeoutSeconds: TimeInterval = 24 * 60 * 60

    /// Why a message got no answer from the agent.
    enum Failure: LocalizedError, Equatable {
        case notRunning
        case interrupted(String)
        case refused(status: Int)

        var errorDescription: String? {
            switch self {
            case .notRunning:
                return "mirroir's background agent does not answer on this Mac: open the mirroir app."
            case .interrupted(let reason):
                return "mirroir's background agent stopped answering (\(reason)). Read the screen before going on: "
                    + "the action may have been done."
            case .refused(let status):
                return "mirroir's background agent refused the request (HTTP \(status)): open the mirroir app."
            }
        }
    }

    /// The requests a cancel can still stop, by their id.
    private struct Requests {
        var waiting: Set<RequestID> = []
        var running: [RequestID: Task<Void, Never>] = [:]
        /// A message waited for the agent in vain: the next ones ask once each until it answers.
        var gaveUp = false
        /// What the client called itself last.
        var clientName: String?
    }

    /// Tells this client's calls from those of another `connect`; an answer the owner gives for a session
    /// ends with this process.
    private let session = UUID().uuidString
    private let agent: @Sendable () throws -> Agent
    private let startWait: TimeInterval
    private let http: URLSession
    private let requests = OSAllocatedUnfairLock(initialState: Requests())

    /// - Parameter agent: asked for each message, since installing the agent again can move it.
    init(startWait: TimeInterval = AgentBridge.startWaitSeconds, agent: @escaping @Sendable () throws -> Agent) {
        self.agent = agent
        self.startWait = startWait
        let configuration = URLSessionConfiguration.ephemeral
        // The token stays on this Mac, whatever proxy its settings name.
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = Self.callTimeoutSeconds
        configuration.timeoutIntervalForResource = Self.callTimeoutSeconds
        http = URLSession(configuration: configuration)
    }

    /// Serve the client on `input` and `output` until `input` ends.
    func run(input: FileHandle = .standardInput, output: FileHandle = .standardOutput) {
        let loop = SerialJobLoop()
        let client = StdioSession(output: output, onClosed: { loop.close() })
        let reader = Thread { [self] in
            MCPServer.readLines(from: input) { route($0, client: client, loop: loop) }
            loop.close()
        }
        reader.name = "mirroir-mcp stdin"
        reader.start()
        loop.runUntilClosed()
    }

    private func route(_ line: Data, client: StdioSession, loop: SerialJobLoop) {
        switch StdioLineClassifier.classify(line) {
        case .ignored, .clientResponse:
            // The endpoint asks its clients nothing, so there is no answer to pass on.
            return
        case .malformed(let code, let message):
            loop.submit { Self.answer(nil, code: code, message, to: client) }
        case .cancel(let id, _):
            requests.withLock { state in
                state.waiting.remove(id)
                state.running[id]?.cancel()
            }
        case .message(let request):
            if let id = request.id { requests.withLock { _ = $0.waiting.insert(id) } }
            loop.submit { [self] in forward(line, request, to: client) }
        }
    }

    /// Send one message and write what comes back. It returns once the agent has answered.
    private func forward(_ line: Data, _ request: JSONRPCRequest, to client: StdioSession) {
        let done = DispatchSemaphore(value: 0)
        // Started under the lock, so a cancel finds the request waiting or running, never between.
        let started = requests.withLock { state -> Bool in
            if let id = request.id, state.waiting.remove(id) == nil { return false }
            let task = Task { [self] in
                defer { done.signal() }
                do {
                    try await exchange(line, request, with: client)
                } catch {
                    // A cancelled request gets no answer.
                    guard !Task.isCancelled, let id = request.id else { return }
                    Self.answer(id, code: MCPHTTPEndpoint.ErrorCode.internalError, error.localizedDescription, to: client)
                }
            }
            if let id = request.id { state.running[id] = task }
            return true
        }
        guard started else { return }
        done.wait()
        if let id = request.id { requests.withLock { _ = $0.running.removeValue(forKey: id) } }
    }

    private func exchange(_ line: Data, _ request: JSONRPCRequest, with client: StdioSession) async throws {
        let (bytes, response) = try await reach(line, request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let isStream = response.mimeType == SSEFrame.contentType
        var answered = request.id == nil
        // An event carries its message on one line; a plain reply is one line of JSON.
        func pass(_ line: Data) {
            guard let message = isStream ? Self.eventData(line) : line,
                  let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any],
                  object["jsonrpc"] != nil else { return }
            if object["method"] == nil { answered = true }
            client.write(message)
        }
        do {
            // Split at the newline byte alone: a text read off the screen may hold a Unicode line separator.
            var line = Data()
            for try await byte in bytes {
                if byte == UInt8(ascii: "\n") {
                    pass(line)
                    line.removeAll(keepingCapacity: true)
                } else {
                    line.append(byte)
                }
            }
            pass(line)
        } catch {
            throw Failure.interrupted(error.localizedDescription)
        }
        guard !answered else { return }
        throw status == HTTPStatus.ok || status == HTTPStatus.accepted
            ? Failure.interrupted("no answer") : Failure.refused(status: status)
    }

    private enum HTTPStatus {
        static let ok = 200
        static let accepted = 202
    }

    /// Post `line` to the agent, waiting for one that is still starting. A request the agent may have
    /// read is never sent twice: it could tap twice.
    private func reach(_ line: Data, _ request: JSONRPCRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        let deadline = Date().addingTimeInterval(requests.withLock { $0.gaveUp } ? 0 : startWait)
        let name = LocalClientHeaders.name(in: request)
        let client = requests.withLock { state in
            if let name { state.clientName = name }
            return LocalClient(name: state.clientName, session: session)
        }
        while true {
            let post = try Self.post(line, request, from: client, to: try agent())
            do {
                let reply = try await http.bytes(for: post, delegate: RedirectRefusal())
                requests.withLock { $0.gaveUp = false }
                return reply
            } catch let error as URLError where error.code == .cannotConnectToHost {
                guard Date() < deadline else {
                    requests.withLock { $0.gaveUp = true }
                    throw Failure.notRunning
                }
                try await Task.sleep(nanoseconds: Self.retryNanoseconds)
            } catch {
                throw Failure.interrupted(error.localizedDescription)
            }
        }
    }

    /// The HTTP request that carries `line`, with the headers its protocol revision asks for.
    static func post(_ line: Data, _ request: JSONRPCRequest, from client: LocalClient, to agent: Agent) throws -> URLRequest {
        guard let url = URL(string: "http://\(LoopbackListener.host):\(agent.port)\(MCPHTTPEndpoint.path)") else {
            throw Failure.notRunning
        }
        var post = URLRequest(url: url)
        post.httpMethod = "POST"
        post.httpBody = line
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.setValue("application/json, \(SSEFrame.contentType)", forHTTPHeaderField: "Accept")
        post.setValue("Bearer \(agent.token)", forHTTPHeaderField: "Authorization")
        for (header, value) in LocalClientHeaders.fields(for: client) {
            post.setValue(headerValue(value), forHTTPHeaderField: header)
        }
        if let version = request.params?.member("_meta")?.member(MCPServer.MetaKey.protocolVersion)?.asString() {
            post.setValue(headerValue(version), forHTTPHeaderField: MCPHTTPEndpoint.Header.protocolVersion)
            post.setValue(headerValue(request.method), forHTTPHeaderField: MCPHTTPEndpoint.Header.method)
            if let tool = request.params?.getToolName() {
                post.setValue(headerValue(tool), forHTTPHeaderField: MCPHTTPEndpoint.Header.name)
            }
        }
        return post
    }

    /// `text` as a header may carry it.
    private static func headerValue(_ text: String) -> String {
        guard !MCPHTTPEndpoint.isValidHeaderValue(text) else { return text }
        return MCPHTTPEndpoint.base64Prefix + Data(text.utf8).base64EncodedString() + MCPHTTPEndpoint.base64Suffix
    }

    /// The message of an event's `data:` line; nil for its other lines.
    private static func eventData(_ line: Data) -> Data? {
        let field = Data("data:".utf8)
        guard line.starts(with: field) else { return nil }
        return Data(line.dropFirst(field.count).drop { $0 == UInt8(ascii: " ") })
    }

    private static func answer(_ id: RequestID?, code: Int, _ message: String, to client: StdioSession) {
        let response = JSONRPCResponse(id: id, result: nil, error: JSONRPCError(code: code, message: message))
        guard let data = try? JSONEncoder().encode(response) else { return }
        client.write(data)
    }
}
