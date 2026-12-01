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
// ABOUTME: The viewer's HTTP port on 127.0.0.1: serves the page's files and upgrades GET /rfb to an RFB WebSocket.
// ABOUTME: Host, Origin and the token are judged on the request head; nothing is served or upgraded before they pass.

import Foundation
import Network

/// The files the viewer's page is made of, by request path.
struct ViewerAsset: Sendable {
    let contentType: String
    let bytes: [UInt8]
}

/// Accepts the browser: one request per connection for the page's files, or
/// one upgrade that turns the connection into an RFB session.
final class ViewerHTTPListener: @unchecked Sendable {

    /// Most bytes taken from a connection in one read.
    private static let readChunkBytes = 16 * 1024

    /// The page's Content-Security-Policy: its own files only, no inline code,
    /// its WebSocket, and no framing by another site (a framed viewer could be
    /// clicked through without the user seeing it).
    static let contentSecurityPolicy = "default-src 'none'; script-src 'self'; style-src 'self'; "
        + "img-src 'self' data: blob:; connect-src 'self' ws: wss:; base-uri 'none'; "
        + "form-action 'none'; frame-ancestors 'none'"

    private let config: ViewerEndpointConfig
    private let hub: ViewerHub
    private let assets: [String: ViewerAsset]
    private let readTimeout: TimeInterval
    private let onFailure: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "mirroir.viewer.http")
    private let lock = NSLock()
    private var listener: NWListener?
    private var boundConfig: ViewerEndpointConfig?

    /// - Parameters:
    ///   - config: Port, token and extra origins. Port 0 lets the system choose;
    ///     the Host check then uses the port actually bound.
    ///   - assets: The page's files by path; any other path is 404.
    init(config: ViewerEndpointConfig, hub: ViewerHub, assets: [String: ViewerAsset],
         readTimeout: TimeInterval = NetworkHTTPServer.readTimeout,
         onFailure: @escaping @Sendable (String) -> Void) {
        self.config = config
        self.hub = hub
        self.assets = assets
        self.readTimeout = readTimeout
        self.onFailure = onFailure
    }

    /// The port actually bound, once started.
    var boundPort: UInt16? { lock.withLock { listener?.port?.rawValue } }

    /// Bind and start accepting.
    ///
    /// - Throws: `HTTPServerError` when the port cannot be bound.
    func start() throws {
        let started = try LoopbackListener.start(
            port: config.port, queue: queue,
            newConnection: { [weak self] connection in self?.accept(connection) },
            onFailure: onFailure)
        let port = started.port?.rawValue ?? config.port
        lock.withLock {
            listener = started
            boundConfig = ViewerEndpointConfig(port: port, token: config.token, allowedOrigins: config.allowedOrigins)
        }
    }

    func stop() {
        lock.withLock {
            LoopbackListener.stop(listener)
            listener = nil
        }
    }

    /// Runs on `queue`.
    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        let state = ReadState()
        queue.asyncAfter(deadline: .now() + readTimeout) {
            guard !state.done else { return }
            state.done = true
            connection.cancel()
        }
        read(connection, state: state)
    }

    /// One connection's request head as it arrives; touched on `queue` only.
    private final class ReadState: @unchecked Sendable {
        var buffer = Data()
        var done = false
    }

    /// Runs on `queue`.
    private func read(_ connection: NWConnection, state: ReadState) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readChunkBytes) {
            [weak self] data, _, isComplete, error in
            guard let self, !state.done else { return }
            if let data { state.buffer.append(data) }
            switch HTTPRequestParser.head(of: state.buffer) {
            case .incomplete:
                if isComplete || error != nil {
                    state.done = true
                    connection.cancel()
                } else {
                    self.read(connection, state: state)
                }
            case .rejected(let response):
                state.done = true
                self.finish(connection, with: response)
            case .parsed(let head):
                state.done = true
                let leftover = [UInt8](state.buffer.suffix(from: state.buffer.startIndex + head.bodyOffset))
                self.answer(head.request(body: Data()), leftover: leftover, on: connection)
            }
        }
    }

    /// Runs on `queue`.
    private func answer(_ request: HTTPRequest, leftover: [UInt8], on connection: NWConnection) {
        guard let config = lock.withLock({ boundConfig }) else { return connection.cancel() }
        switch ViewerUpgradeCheck.judge(request, config: config) {
        case .refuse(let response):
            DebugLog.log("viewer", "HTTP \(request.method) \(request.path) refused: \(response.status)")
            finish(connection, with: response)
        case .serve:
            guard let asset = assets[request.path] else {
                return finish(connection, with: .text(404, "Not found."))
            }
            finish(connection, with: HTTPResponse(
                status: 200,
                headers: ["Content-Type": asset.contentType, "Cache-Control": "no-store",
                          "X-Content-Type-Options": "nosniff",
                          "Content-Security-Policy": Self.contentSecurityPolicy],
                body: Data(asset.bytes)))
        case .upgrade(let acceptKey):
            connection.send(content: Data(ViewerUpgradeCheck.switchingProtocols(acceptKey: acceptKey)),
                            completion: .contentProcessed { _ in })
            let transport = NetworkViewerTransport(connection: connection, framing: .webSocket, queue: queue,
                                                   initialBytes: leftover)
            do {
                let session = try RFBClientSession(hub: hub, transport: transport, auth: .preAuthenticatedToken,
                                                   kind: "web", throttle: nil)
                session.start()
            } catch {
                DebugLog.persist("viewer", "WebSocket session refused: \(error)")
                connection.cancel()
            }
        }
    }

    /// Runs on `queue`. Writes the response and closes the connection.
    private func finish(_ connection: NWConnection, with response: HTTPResponse) {
        connection.send(content: response.serialized(), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
