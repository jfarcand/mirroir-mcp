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
// ABOUTME: The relay tunnel's transport: a WebSocket over TLS 1.3 to the relay hostname, one binary message per frame.
// ABOUTME: The relay's certificate is validated as usual; an operator's own CA file adds anchors, and nothing turns validation off.

import Foundation
import Security

/// Dials relays with URLSession.
struct RelayWebSocketDialer: RelayTransportDialing {

    /// Why the extra CA file is refused.
    enum TrustError: LocalizedError, Equatable {
        case noCertificate(String)

        var errorDescription: String? {
            switch self {
            case .noCertificate(let path): return "\(path) holds no PEM certificate."
            }
        }
    }

    /// Certificates trusted beside the system roots, each in DER; empty for a public relay.
    /// Held as bytes: a dialer is shared between queues, and `SecCertificate` is not
    /// `Sendable` in every SDK this builds with.
    let extraAnchors: [Data]
    /// Seconds the TCP connection, TLS and the upgrade may take together.
    var dialTimeout: TimeInterval = RelayTunnelLimits.dialTimeout

    /// - Parameter trustedCAFile: A PEM file of CA certificates of a
    ///   self-hosted relay, or nil to trust the system roots alone.
    /// - Throws: `TrustError`, or the file's read error.
    init(trustedCAFile: String?) throws {
        guard let trustedCAFile else {
            extraAnchors = []
            return
        }
        let pem = try String(contentsOfFile: trustedCAFile, encoding: .utf8)
        let anchors = (try? TLSIdentityLoader.parseCertificates(pem)) ?? []
        guard !anchors.isEmpty else { throw TrustError.noCertificate(trustedCAFile) }
        extraAnchors = anchors.map { SecCertificateCopyData($0) as Data }
    }

    func dial(_ endpoint: RelayEndpoint, onEvent: @escaping @Sendable (RelayTransportEvent) -> Void) -> any RelayTransport {
        let transport = RelayWebSocketTransport(extraAnchors: extraAnchors, dialTimeout: dialTimeout, onEvent: onEvent)
        transport.start(endpoint)
        return transport
    }
}

/// One WebSocket connection to a relay.
final class RelayWebSocketTransport: NSObject, RelayTransport, URLSessionWebSocketDelegate, @unchecked Sendable {
    // @unchecked Sendable: mutable state is guarded by `lock`; the anchors are immutable.

    /// The operator's own anchors, each in DER.
    private let extraAnchors: [Data]
    private let dialTimeout: TimeInterval
    private let onEvent: @Sendable (RelayTransportEvent) -> Void
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var opened = false
    private var ended = false
    private var certificateFailure: String?

    init(extraAnchors: [Data], dialTimeout: TimeInterval,
         onEvent: @escaping @Sendable (RelayTransportEvent) -> Void) {
        self.extraAnchors = extraAnchors
        self.dialTimeout = dialTimeout
        self.onEvent = onEvent
    }

    func start(_ endpoint: RelayEndpoint) {
        guard let url = endpoint.tunnelURL else { return finish(.connectFailed("no URL for \(endpoint.host)")) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
        // The device proves itself inside the tunnel: the upgrade carries no cookie and no credential.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: url, protocols: [RelayTunnelLimits.subprotocol])
        task.maximumMessageSize = RelayTunnelLimits.maxMessage
        lock.withLock {
            self.session = session
            self.task = task
        }
        task.resume()
        // TCP, TLS and the upgrade share one deadline. URLSession's own request timeout stays at its
        // default: it also runs while an open tunnel is quiet, where the tunnel's keepalive decides.
        Self.timers.asyncAfter(deadline: .now() + dialTimeout) { [weak self] in self?.giveUpDial() }
    }

    private static let timers = DispatchQueue(label: "mirroir.relay.dial")

    /// The dial deadline passed: a connection that has not upgraded is dropped.
    private func giveUpDial() {
        guard let task = lock.withLock({ opened || ended ? nil : task }) else { return }
        task.cancel()
        finish(.connectFailed("no answer from the relay within \(Int(dialTimeout)) s"))
    }

    func send(_ message: [UInt8], completion: @escaping @Sendable (Bool) -> Void) {
        guard let task = lock.withLock({ ended ? nil : task }) else { return completion(false) }
        task.send(.data(Data(message))) { error in completion(error == nil) }
    }

    func close() {
        let task = lock.withLock { self.task }
        task?.cancel(with: .normalClosure, reason: nil)
        finish(.lost)
    }

    private func receiveNext() {
        guard let task = lock.withLock({ ended ? nil : task }) else { return }
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.data(let data)):
                self.deliver(.binary(Array(data)))
                self.receiveNext()
            case .success(.string):
                self.deliver(.text)
                self.receiveNext()
            case .success:
                self.receiveNext()
            case .failure(let error):
                // The tunnel ends with FRAME_TOO_LARGE. URLSession has ended the task with the
                // message it refused to reassemble, so the GOAWAY the tunnel hands over is not sent.
                if Self.isMessageTooLarge(error) { return self.deliver(.oversize) }
                self.finish(.lost)
            }
        }
    }

    private func deliver(_ event: RelayTransportEvent) {
        guard !lock.withLock({ ended }) else { return }
        onEvent(event)
    }

    /// Report the end once, and let go of the session, which holds this delegate.
    private func finish(_ end: RelayTransportEnd) {
        let session = lock.withLock { () -> URLSession? in
            guard !ended else { return nil }
            ended = true
            defer { self.session = nil }
            return self.session
        }
        guard let session else { return }
        session.finishTasksAndInvalidate()
        onEvent(.ended(end))
    }

    /// A message past `maximumMessageSize` fails the receive with `EMSGSIZE`.
    static func isMessageTooLarge(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain, error.code == Int(EMSGSIZE) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(EMSGSIZE)
        }
        return false
    }

    /// URL loading errors that mean the relay's own certificate did not validate.
    static let serverCertificateErrors: Set<Int> = [
        NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
        NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
    ]

    /// URL loading errors that mean the other end asked this Mac for a certificate, or
    /// rejected one. They say nothing about the relay's certificate: the dial failed as any other does.
    static let clientCertificateErrors: Set<Int> = [
        NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired,
    ]
    /// What the detail of a failed dial says first when its error is one of `clientCertificateErrors`.
    static let clientCertificateDemand = "a client certificate was asked for or rejected"

    /// How a dial that failed with `failure` before the upgrade ended.
    static func end(ofFailedDial failure: NSError) -> RelayTransportEnd {
        guard failure.domain == NSURLErrorDomain else { return .connectFailed(failure.localizedDescription) }
        if serverCertificateErrors.contains(failure.code) { return .certificateInvalid(failure.localizedDescription) }
        if clientCertificateErrors.contains(failure.code) {
            return .connectFailed("\(clientCertificateDemand): \(failure.localizedDescription)")
        }
        return .connectFailed(failure.localizedDescription)
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        guard `protocol` == RelayTunnelLimits.subprotocol else {
            webSocketTask.cancel(with: .protocolError, reason: nil)
            return finish(.subprotocolMissing)
        }
        lock.withLock { opened = true }
        deliver(.opened)
        receiveNext()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        finish(.lost)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (wasOpened, certificate) = lock.withLock { (opened, certificateFailure) }
        if wasOpened { return finish(.lost) }
        if let certificate { return finish(.certificateInvalid(certificate)) }
        if let status = (task.response as? HTTPURLResponse)?.statusCode, status != Self.switchingProtocols {
            return finish(.httpStatus(status))
        }
        let failure = (error as NSError?) ?? NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown)
        finish(Self.end(ofFailedDial: failure))
    }

    private static let switchingProtocols = 101

    /// Validate the relay's certificate for the name dialled: against the
    /// system roots, and the operator's own anchors when there are any.
    ///
    /// The refusal is made here, with or without anchors of the operator: the error
    /// URLSession completes with after its own refusal does not always name the
    /// certificate (a chain under an unknown root can end as a plain TLS failure).
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return completionHandler(.performDefaultHandling, nil)
        }
        let anchors = extraAnchors.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        if !anchors.isEmpty {
            SecTrustSetAnchorCertificates(trust, anchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, false)
        }
        var failure: CFError?
        guard SecTrustEvaluateWithError(trust, &failure) else {
            let detail = failure.map { CFErrorCopyDescription($0) as String } ?? "the certificate chain is not trusted"
            lock.withLock { certificateFailure = detail }
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        // With the system roots alone, URLSession's own checks still run on a chain that passed here.
        if anchors.isEmpty { return completionHandler(.performDefaultHandling, nil) }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
