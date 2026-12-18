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
// ABOUTME: Asks SSLMate's Cert Spotter API which certificates were logged for the relay hostname, wildcards included,
// ABOUTME: over HTTPS checked against the system roots; an optional API key goes as a bearer token and is never logged.

import Foundation

/// The certificate watch's network: one GET per page of Cert Spotter's issuances.
final class CertSpotterClient: CertificateLogFetching, @unchecked Sendable {
    // @unchecked Sendable: every stored property is a `let` of a thread-safe type.

    /// The issuances endpoint of Cert Spotter's API.
    static let endpoint = "https://api.certspotter.com/v1/issuances"
    /// Seconds one request may wait for its next byte.
    static let requestTimeout: TimeInterval = 30
    /// Seconds one request may take in all, so a reply that trickles in never holds the watch up.
    static let resourceTimeout: TimeInterval = 60
    /// What the client calls itself, with where to reach the project, as SSLMate asks.
    static let userAgent = "mirroir-mcp/\(MirroirVersion.current) certificate-watch (+https://mirroir.dev/)"

    private let apiKey: String
    private let session: URLSession

    /// - Parameter apiKey: A Cert Spotter API key, or empty to ask without one.
    init(apiKey: String) {
        self.apiKey = apiKey
        session = URLSession(configuration: Self.configuration(), delegate: RefuseRedirects(), delegateQueue: nil)
    }

    /// The session's configuration: no cookies, no cache, and both timeouts bounded.
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        return configuration
    }

    deinit { session.invalidateAndCancel() }

    /// The request for the issuances of `hostname` after `cursor`: wildcards that cover it included,
    /// each with its DNS names, and the API key as a bearer token when there is one.
    static func request(hostname: String, after cursor: String?, apiKey: String) -> URLRequest? {
        guard var components = URLComponents(string: endpoint) else { return nil }
        var items = [URLQueryItem(name: "domain", value: hostname),
                     URLQueryItem(name: "match_wildcards", value: "true"),
                     URLQueryItem(name: "expand", value: "dns_names")]
        if let cursor { items.append(URLQueryItem(name: "after", value: cursor)) }
        components.queryItems = items
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        return request
    }

    func issuances(hostname: String, after cursor: String?) throws -> CertificateLogResponse {
        guard let request = Self.request(hostname: hostname, after: cursor, apiKey: apiKey) else {
            throw CertificateWatchError.transport("no request URL for \(hostname)")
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

        func response() throws -> CertificateLogResponse {
            if let error { throw CertificateWatchError.transport(error.localizedDescription) }
            guard let http else { throw CertificateWatchError.transport("no HTTP answer") }
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields {
                guard let name = name as? String, let value = value as? String else { continue }
                headers[name.lowercased()] = value
            }
            return CertificateLogResponse(status: http.statusCode, headers: headers, body: data ?? Data())
        }
    }

    /// Refuses redirects, so the API key never goes to another host.
    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        // @unchecked Sendable: no state.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
