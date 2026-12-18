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
// ABOUTME: Sends ACME requests over HTTPS with URLSession, checked against the system roots and an optional extra CA file.
// ABOUTME: One blocking call per request, no redirects followed, no cookies or cache; the bodies are never logged.

import Foundation

/// The ACME client's network, for a public authority or a test one (Pebble) with its own CA.
final class ACMEURLSessionTransport: ACMEHTTPTransporting, @unchecked Sendable {
    // @unchecked Sendable: every stored property is a `let` of a thread-safe type.

    /// Seconds one request may take.
    static let requestTimeout: TimeInterval = 30
    /// What the client calls itself (RFC 8555 section 6.1 asks for a User-Agent).
    static let userAgent = "mirroir-mcp-acme"

    private let anchors: [Data]
    private let session: URLSession

    /// - Parameter trustedCAFile: A PEM file of CA certificates trusted instead of the system roots, or nil.
    /// - Throws: `RelayServerTrust.TrustError` or the file's read error.
    init(trustedCAFile: String?) throws {
        anchors = try RelayServerTrust.anchors(trustedCAFile: trustedCAFile)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.requestTimeout
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        let delegate = Delegate()
        delegate.anchors = anchors
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func send(url: URL, body: Data?) throws -> ACMEHTTPResponse {
        var request = URLRequest(url: url)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue(ACMEJWS.contentType, forHTTPHeaderField: "Content-Type")
        }
        let done = DispatchSemaphore(value: 0)
        let result = TaskResult()
        session.dataTask(with: request) { data, response, error in
            result.set(data: data, response: response as? HTTPURLResponse, error: error)
            done.signal()
        }.resume()
        done.wait()
        return try result.response()
    }

    /// The answer of one task, handed from URLSession's queue to the waiting thread.
    private final class TaskResult: @unchecked Sendable {
        // @unchecked Sendable: written once before the semaphore is signalled, read after it.
        private var data: Data?
        private var http: HTTPURLResponse?
        private var error: Error?

        func set(data: Data?, response: HTTPURLResponse?, error: Error?) {
            self.data = data
            self.http = response
            self.error = error
        }

        func response() throws -> ACMEHTTPResponse {
            if let error { throw ACMEError.transport(error.localizedDescription) }
            guard let http else { throw ACMEError.transport("no HTTP answer") }
            var headers: [String: [String]] = [:]
            for (name, value) in http.allHeaderFields {
                guard let name = name as? String, let value = value as? String else { continue }
                headers[name.lowercased(), default: []].append(value)
            }
            return ACMEHTTPResponse(status: http.statusCode, headers: headers, body: data ?? Data())
        }
    }

    /// Checks the authority's certificate and refuses redirects.
    private final class Delegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        // @unchecked Sendable: `anchors` is set once, before the first request.
        var anchors: [Data] = []

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let answer = RelayServerTrust.evaluate(challenge, extraAnchors: anchors)
            completionHandler(answer.disposition, answer.credential)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
