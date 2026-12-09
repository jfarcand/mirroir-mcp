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
// ABOUTME: An in-test relay that answers HTTP/1.1 over TLS on loopback from a script, and records each connection's requests in order.
// ABOUTME: Real sockets and a test CA, so the pairing client's URLSession is exercised as shipped: reuse, closes, redirects and slow answers.

import Foundation
import Network
import XCTest
@testable import mirroir_mcp

/// The in-test HTTP endpoint of a relay. Connections are kept open between requests,
/// as a relay keeps them, until the test closes the idle ones.
final class RelayScriptedHTTPServer: @unchecked Sendable {
    // @unchecked Sendable: mutable state is guarded by `lock`; NWConnection is thread-safe.

    /// One request as it arrived.
    struct Request: Sendable {
        /// The index of the accepted connection it came on, from 0.
        let connection: Int
        /// Its place among the requests of that connection, from 0.
        let indexOnConnection: Int
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data

        func header(_ name: String) -> String? { headers[name.lowercased()] }
    }

    /// What the script answers.
    struct Answer: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()
        /// Seconds between two bytes of the answer; nil sends it whole.
        var byteEvery: TimeInterval?

        static func json(_ status: Int, _ text: String, headers: [String: String] = [:]) -> Answer {
            Answer(status: status, headers: headers.merging(["Content-Type": "application/json"]) { first, _ in first },
                   body: Data(text.utf8))
        }
    }

    let certificates: TLSTestCertificates
    let port: UInt16
    private let listener: NWListener
    private let lock = NSLock()
    private var accepted: [NWConnection] = []
    private var served: [Request] = []
    private var counts: [Int: Int] = [:]

    private static let headEnd = Data("\r\n\r\n".utf8)

    init(certificate: RelayLoopbackServer.Certificate = .valid,
         script: @escaping @Sendable (Request) -> Answer) throws {
        certificates = try TLSTestCertificates()
        switch certificate {
        case .valid: try certificates.makeChain()
        case .expired: try certificates.makeChain(leaf: .expired)
        case .forAnotherName: try certificates.makeChain(subjectAltName: RelayLoopbackServer.anotherName)
        }
        let identity = try TLSIdentityLoader.load(certificatePath: certificates.path("fullchain.pem"),
                                                  keyPath: certificates.path("leaf.key"))
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity.identity)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = LoopbackListener.localEndpoint(port: 0)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        let box = Box()
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { connection in
            guard let server = box.server else { return connection.cancel() }
            let index = server.lock.withLock { () -> Int in
                server.accepted.append(connection)
                return server.accepted.count - 1
            }
            connection.start(queue: .global())
            server.read(connection, index: index, buffered: Data(), script: script)
        }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 5) == .success, let bound = listener.port?.rawValue else {
            throw CocoaError(.featureUnsupported)
        }
        port = bound
        box.server = self
    }

    /// Lets the listener's handlers, made before `self` exists, reach it.
    private final class Box: @unchecked Sendable {
        weak var server: RelayScriptedHTTPServer?
    }

    var requests: [Request] { lock.withLock { served } }
    var connectionCount: Int { lock.withLock { accepted.count } }
    var url: String { "https://localhost:\(port)" }
    var rootFile: String { certificates.path("root.pem") }
    func endpoint() throws -> RelayEndpoint { try RelayEndpoint(url) }

    /// Close every accepted connection: with TLS's close and FIN, or cut with neither.
    func closeConnections(abruptly: Bool) {
        for connection in lock.withLock({ accepted }) {
            if abruptly { connection.forceCancel() } else { connection.cancel() }
        }
    }

    func stop() {
        listener.cancel()
        closeConnections(abruptly: true)
        certificates.remove()
    }

    private func read(_ connection: NWConnection, index: Int, buffered: Data,
                      script: @escaping @Sendable (Request) -> Answer) {
        if let (request, rest) = parse(buffered, connection: index) {
            lock.withLock { served.append(request) }
            return send(script(request), on: connection) { [weak self] in
                self?.read(connection, index: index, buffered: rest, script: script)
            }
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, let data, !data.isEmpty, error == nil else { return connection.cancel() }
            self.read(connection, index: index, buffered: buffered + data, script: script)
            if isComplete { connection.cancel() }
        }
    }

    /// One whole request at the start of `buffer`, and the bytes after it; nil while it is incomplete.
    private func parse(_ buffer: Data, connection: Int) -> (Request, Data)? {
        guard let headRange = buffer.range(of: Self.headEnd) else { return nil }
        let head = String(decoding: buffer[buffer.startIndex..<headRange.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        let bodyStart = headRange.upperBound
        guard buffer.endIndex - bodyStart >= length else { return nil }
        let body = Data(buffer[bodyStart..<bodyStart + length])
        let place = lock.withLock { () -> Int in
            defer { counts[connection, default: 0] += 1 }
            return counts[connection, default: 0]
        }
        let request = Request(connection: connection, indexOnConnection: place, method: String(requestLine[0]),
                              path: String(requestLine[1]), headers: headers, body: body)
        return (request, Data(buffer[(bodyStart + length)...]))
    }

    private func send(_ answer: Answer, on connection: NWConnection, then next: @escaping @Sendable () -> Void) {
        var text = "HTTP/1.1 \(answer.status) Scripted\r\nContent-Length: \(answer.body.count)\r\n"
        for (name, value) in answer.headers { text += "\(name): \(value)\r\n" }
        let bytes = Data((text + "\r\n").utf8) + answer.body
        guard let pace = answer.byteEvery else {
            return connection.send(content: bytes, completion: .contentProcessed { _ in next() })
        }
        trickle(Array(bytes), at: 0, every: pace, on: connection, then: next)
    }

    private func trickle(_ bytes: [UInt8], at index: Int, every pace: TimeInterval, on connection: NWConnection,
                         then next: @escaping @Sendable () -> Void) {
        guard index < bytes.count else { return next() }
        connection.send(content: Data([bytes[index]]), completion: .contentProcessed { [weak self] error in
            guard error == nil else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + pace) {
                self?.trickle(bytes, at: index + 1, every: pace, on: connection, then: next)
            }
        })
    }
}
