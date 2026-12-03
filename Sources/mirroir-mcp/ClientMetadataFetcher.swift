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
// ABOUTME: Fetches a client metadata document over HTTPS: the name is resolved first and every address must be public,
// ABOUTME: redirects are refused, the body is capped while it streams, and the whole fetch has one deadline.

import Darwin
import Foundation
import HelperLib
import Security

/// The production `ClientMetadataFetching`. The URL was chosen by whoever
/// sent the authorization request, so the fetch is held to rules that keep it
/// from reaching anything but a public web server:
/// - the host is resolved first, and every address it resolves to must pass
///   `admits` (by default: globally routable per `AddressDenyList`);
/// - the address the connection actually reached must pass `admits` too, or
///   the answer is discarded: a name that resolves again to another address
///   (DNS rebinding) cannot hand back what an internal server said;
/// - a redirect is never followed: the 3xx itself is the answer, and refused;
/// - the body is counted as it arrives and the fetch cancelled past `maxBytes`;
/// - resolution, connection and body share one `timeout`.
final class ClientMetadataFetcher: ClientMetadataFetching, @unchecked Sendable {
    // @unchecked Sendable: every stored property is a `let` of a Sendable value.

    private let timeout: TimeInterval
    private let connectTimeout: TimeInterval
    private let maxBytes: Int
    private let admits: @Sendable (String) -> Bool
    private let anchors: [SecCertificate]
    private let resolver: @Sendable (String, TimeInterval) -> [String]?

    /// - Parameters:
    ///   - admits: Whether an address the host resolves to may be connected to.
    ///   - anchors: The roots a server certificate must chain to; empty means
    ///     the system's trust store, as in production.
    ///   - resolver: Resolves a host within a time limit: `resolve(_:within:)` in production.
    init(timeout: TimeInterval = TimeInterval(TimingConstants.oauthMetadataFetchTimeoutSeconds),
         connectTimeout: TimeInterval = TimeInterval(TimingConstants.oauthMetadataConnectTimeoutSeconds),
         maxBytes: Int = TimingConstants.oauthMaxMetadataDocumentBytes,
         admits: @escaping @Sendable (String) -> Bool = { AddressDenyList.isGlobal($0) == true },
         anchors: [SecCertificate] = [],
         resolver: @escaping @Sendable (String, TimeInterval) -> [String]? = { resolve($0, within: $1) }) {
        self.timeout = timeout
        self.connectTimeout = connectTimeout
        self.maxBytes = maxBytes
        self.admits = admits
        self.anchors = anchors
        self.resolver = resolver
    }

    func fetch(_ url: URL) -> ClientMetadataFetch {
        guard url.scheme == ResourceIdentifier.scheme, let host = url.host, !host.isEmpty else {
            return .refused("the document URL is not https")
        }
        let deadline = Date() + timeout
        guard let addresses = resolver(host, timeout) else {
            return .unreachable("\(host) did not resolve in time")
        }
        guard !addresses.isEmpty else { return .unreachable("\(host) has no address") }
        guard addresses.allSatisfy(admits) else {
            return .refused("\(host) resolves to an address that is not public")
        }
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { return .unreachable("the fetch ran out of time") }
        return download(url, within: remaining)
    }

    // MARK: - Resolution

    /// The numeric addresses `host` resolves to, or nil when resolution did
    /// not finish within `seconds`. A stalled lookup is abandoned, not waited for.
    static func resolve(_ host: String, within seconds: TimeInterval) -> [String]? {
        let result = ResolutionBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            result.set(addresses(of: host))
            done.signal()
        }
        guard done.wait(timeout: .now() + seconds) == .success else { return nil }
        return result.get()
    }

    /// One lookup's answer, handed from the resolving thread.
    private final class ResolutionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [String] = []
        func set(_ addresses: [String]) { lock.withLock { value = addresses } }
        func get() -> [String] { lock.withLock { value } }
    }

    /// `getaddrinfo` for TCP, every result as numeric text.
    private static func addresses(of host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(first) }
        var found: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if let address = entry.pointee.ai_addr,
               getnameinfo(address, entry.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0,
                           NI_NUMERICHOST) == 0 {
                found.append(String(cString: buffer))
            }
            cursor = entry.pointee.ai_next
        }
        return found
    }

    // MARK: - Download

    private func download(_ url: URL, within seconds: TimeInterval) -> ClientMetadataFetch {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = min(connectTimeout, seconds)
        configuration.timeoutIntervalForResource = seconds
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        let delegate = DownloadDelegate(maxBytes: maxBytes, anchors: anchors, admits: admits)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: seconds)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request).resume()
        guard delegate.finished.wait(timeout: .now() + seconds) == .success else {
            return .unreachable("the fetch ran out of time")
        }
        return delegate.outcome()
    }

    /// Collects one response; its state is under `lock`, `finished` is
    /// signalled once the task completes.
    private final class DownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let finished = DispatchSemaphore(value: 0)
        private let maxBytes: Int
        private let anchors: [SecCertificate]
        private let admits: @Sendable (String) -> Bool
        private let lock = NSLock()
        /// The address the connection reached, from the task's metrics.
        private var remoteAddress: String?
        private var status = 0
        private var cacheControl: String?
        private var body = Data()
        private var oversized = false
        private var failure: String?

        init(maxBytes: Int, anchors: [SecCertificate], admits: @escaping @Sendable (String) -> Bool) {
            self.maxBytes = maxBytes
            self.anchors = anchors
            self.admits = admits
        }

        func outcome() -> ClientMetadataFetch {
            lock.withLock {
                if oversized { return .refused("the document is larger than \(maxBytes) bytes") }
                if let failure, status == 0 { return .unreachable(failure) }
                guard let remoteAddress, admits(remoteAddress) else {
                    return .refused("the connection reached an address that is not public")
                }
                switch status {
                case 200: return .document(body, maxAge: CIMDDocument.maxAge(cacheControl: cacheControl))
                case 300..<400: return .refused("the document URL redirects; redirects are not followed")
                case 500..<600: return .unreachable("the document host answered HTTP \(status)")
                default: return .refused("the document host answered HTTP \(status)")
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let http = response as? HTTPURLResponse
            let tooLarge = response.expectedContentLength > Int64(maxBytes)
            lock.withLock {
                status = http?.statusCode ?? 0
                cacheControl = http?.value(forHTTPHeaderField: "Cache-Control")
                oversized = tooLarge
            }
            completionHandler(tooLarge || http?.statusCode != 200 ? .cancel : .allow)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didFinishCollecting metrics: URLSessionTaskMetrics) {
            let reached = metrics.transactionMetrics.last { $0.remoteAddress != nil }?.remoteAddress
            lock.withLock { remoteAddress = reached }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let over: Bool = lock.withLock {
                body.append(data)
                if body.count > maxBytes { oversized = true }
                return oversized
            }
            if over { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.withLock {
                if let error, failure == nil { failure = error.localizedDescription }
            }
            finished.signal()
        }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard !anchors.isEmpty,
                  challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            SecTrustSetAnchorCertificates(trust, anchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
            guard SecTrustEvaluateWithError(trust, nil) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }
}
