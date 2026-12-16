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
// ABOUTME: Sends a pairing's two requests to a relay over HTTPS with URLSession: TLS 1.3, the relay's certificate checked, no redirect followed.
// ABOUTME: One session for one pairing, closed before the tunnel is dialled; it sends no cookie, no credential and keeps no cache.

import Foundation

/// The bounds of one pairing request.
enum RelayPairingLimits {
    /// The whole request, from its first byte to the last byte of its answer. Long enough
    /// for a relay that waits on its store before it answers.
    static let requestTimeout: TimeInterval = 30
    /// The largest body kept. A larger one is dropped whole; its status and headers are kept.
    static let maxBodyBytes = 16_384
}

/// `RelayPairingExchanging` over URLSession. One request at a time: `post` blocks until
/// its answer, so never call it on the session's delegate queue.
final class RelayPairingHTTPClient: NSObject, RelayPairingExchanging, URLSessionDataDelegate, @unchecked Sendable {
    // @unchecked Sendable: mutable state is guarded by `lock`; the anchors are immutable.

    /// What one request has gathered so far.
    private struct Exchange {
        var body = Data()
        var oversize = false
        var reusedConnection = false
        var certificateFailure: String?
        var finished: DispatchSemaphore
    }

    private let endpoint: RelayEndpoint
    private let extraAnchors: [Data]
    private let timeout: TimeInterval
    private let lock = NSLock()
    private var session: URLSession?
    private var exchanges: [Int: Exchange] = [:]
    private var results: [Int: (response: URLResponse?, error: Error?)] = [:]

    static let retryAfterHeader = "Retry-After"
    static let noAnswer = "no answer from the relay"

    /// - Parameters:
    ///   - trustedCAFile: A PEM file of CA certificates of a relay whose certificate a private authority issued, or nil.
    ///   - timeout: Seconds one whole request may take.
    /// - Throws: `RelayServerTrust.TrustError`, or the file's read error.
    init(endpoint: RelayEndpoint, trustedCAFile: String?,
         timeout: TimeInterval = RelayPairingLimits.requestTimeout) throws {
        self.endpoint = endpoint
        self.timeout = timeout
        extraAnchors = try RelayServerTrust.anchors(trustedCAFile: trustedCAFile)
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
        // The device proves itself with its key, later, in the tunnel: a pairing request carries no cookie and no credential.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func post(_ path: RelayPairingPath, form: Data) -> RelayPairingExchangeResult {
        guard let session = lock.withLock({ session }),
              let url = URL(string: "\(endpoint.url)\(path.rawValue)") else {
            return .failed("the pairing connection is closed")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = form
        request.httpShouldHandleCookies = false
        request.setValue(OAuthHTTP.formMediaType, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(RelayEndpoint.agent, forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: request)
        let finished = DispatchSemaphore(value: 0)
        lock.withLock { exchanges[task.taskIdentifier] = Exchange(finished: finished) }
        task.resume()
        // The whole request has one deadline of its own: an answer that arrives a byte at a
        // time keeps URLSession's idle timer from ever running out.
        let timedOut = finished.wait(timeout: .now() + timeout) == .timedOut
        if timedOut { task.cancel() }
        let (exchange, result) = lock.withLock {
            (exchanges.removeValue(forKey: task.taskIdentifier), results.removeValue(forKey: task.taskIdentifier))
        }
        if let certificate = exchange?.certificateFailure { return .certificateInvalid(certificate) }
        if timedOut { return .failed("\(Self.noAnswer) within \(Int(timeout)) s") }
        if let error = result?.error { return Self.failure(error as NSError) }
        guard let exchange, let response = result?.response as? HTTPURLResponse else { return .failed(Self.noAnswer) }
        return .reply(RelayPairingReply(
            status: response.statusCode, retryAfter: response.value(forHTTPHeaderField: Self.retryAfterHeader),
            body: exchange.oversize ? Data() : exchange.body, reusedConnection: exchange.reusedConnection))
    }

    func close() {
        let session = lock.withLock { () -> URLSession? in
            defer { self.session = nil }
            return self.session
        }
        // The session holds this delegate until it is invalidated.
        session?.invalidateAndCancel()
    }

    /// A request that ended without an answer: on the relay's certificate, or on anything else.
    static func failure(_ error: NSError) -> RelayPairingExchangeResult {
        switch RelayWebSocketTransport.end(ofFailedDial: error) {
        case .certificateInvalid(let detail): return .certificateInvalid(detail)
        case .connectFailed(let detail): return .failed(detail)
        case .lost, .httpStatus, .subprotocolMissing: return .failed(error.localizedDescription)
        }
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let answer = RelayServerTrust.evaluate(challenge, extraAnchors: extraAnchors)
        if let failure = answer.failure {
            // One request runs at a time, so the refusal belongs to it.
            lock.withLock { for key in exchanges.keys { exchanges[key]?.certificateFailure = failure } }
        }
        completionHandler(answer.disposition, answer.credential)
    }

    /// A redirect is an answer, not a place to go: a pairing request is sent to the relay that was named and to no other.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            guard var exchange = exchanges[dataTask.taskIdentifier], !exchange.oversize else { return }
            if exchange.body.count + data.count > RelayPairingLimits.maxBodyBytes {
                // The rest is read and dropped, so the status and the headers of a large answer still arrive.
                exchange.oversize = true
                exchange.body = Data()
            } else {
                exchange.body.append(data)
            }
            exchanges[dataTask.taskIdentifier] = exchange
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let reused = metrics.transactionMetrics.last?.isReusedConnection ?? false
        lock.withLock { exchanges[task.taskIdentifier]?.reusedConnection = reused }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let finished = lock.withLock { () -> DispatchSemaphore? in
            // A request given up at its deadline is no longer waited for: nothing is kept for it.
            guard let exchange = exchanges[task.taskIdentifier] else { return nil }
            results[task.taskIdentifier] = (task.response, error)
            return exchange.finished
        }
        finished?.signal()
    }
}
