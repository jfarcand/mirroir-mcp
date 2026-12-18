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
// ABOUTME: System-boundary protocols for services outside the Mac's own APIs: a vision model, a scene's move picker,
// ABOUTME: the HTTP listener, another Mac's serve, an ACME authority, a Certificate Transparency monitor. Window, input and capture boundaries have their own *Protocols.swift.

import CryptoKit
import Foundation

// MARK: - Vision Completion

/// A vision model a `scene:` step asks to pick one control per frame.
/// The system boundary is a paid, non-deterministic model call; tests stand it in.
protocol VisionCompleting: Sendable {
    /// The model requests are sent to: a scene's drift key, so runs are compared
    /// only with runs of the same model.
    var model: String { get }

    /// Ask about one frame and return the reply, or nil when the model gave none
    /// within `timeoutSeconds`.
    func complete(
        systemPrompt: String, image: ChatCompletionImage, timeoutSeconds: Int
    ) -> ChatCompletionReply?
}

// MARK: - Scene Move Picker

/// What a scene's external move picker answered for one frame.
enum SceneDecisionOutcome: Equatable, Sendable {
    /// It exited 0; its stdout, to be read as one action.
    case answered(String)
    /// It could not start or exited non-zero; why, for the evidence.
    case failed(String)
    /// It ran past its time and was stopped.
    case timedOut
}

/// The external move picker a scenario names for a `decider: required` scene.
/// The system boundary is a user-supplied program; tests stand it in.
protocol SceneDeciding: Sendable {
    /// The command as the scenario wrote it, for the evidence.
    var command: String { get }

    /// Send `input` (one JSON object) and wait at most `timeoutSeconds` for its answer.
    func decide(input: Data, timeoutSeconds: Int) -> SceneDecisionOutcome
}

/// A listener that hands each HTTP request to a responder; `start` throws `HTTPServerError`.
protocol HTTPServing: Sendable {
    func start(responder: HTTPResponder) throws
    var boundPort: UInt16? { get }
    func stop()
}

/// The connection a request arrived on, as the responder sees it while it
/// works: whether the client is still there, and a way to stream events to it.
protocol HTTPExchangeChannel: AnyObject, Sendable {
    /// Whether the client has closed its connection.
    var isAbandoned: Bool { get }
    /// The address the request came from.
    var peer: PeerAddress { get }
    /// Run `hook` when the client closes its connection, or at once if it has.
    func onAbandon(_ hook: @escaping @Sendable () -> Void)
    /// Send one server-sent event carrying `json`. The first event turns the
    /// reply into a `text/event-stream`; the responder then ends it with
    /// `HTTPReply.streamEnded`.
    func sendEvent(_ json: Data)
}

// MARK: - Remote Transport

/// One HTTP request to another Mac's serve or its authorization server.
struct RemoteRequest: Sendable, Equatable {
    var method = "POST"
    let url: URL
    var headers: [String: String] = [:]
    var body: Data?
}

/// What came back: the status and the body.
struct RemoteReply: Sendable, Equatable {
    let status: Int
    let body: Data
}

/// Sends one request to a remote target and waits for its answer.
protocol RemoteTransport: Sendable {
    /// Send `request`; the HTTP status and body, or why nothing came back.
    func send(_ request: RemoteRequest, timeoutSeconds: Double) -> Result<RemoteReply, RemoteTargetError>
}

// MARK: - ACME

/// One HTTP exchange with an ACME authority, as the wire gave it.
struct ACMEHTTPResponse: Sendable, Equatable {
    let status: Int
    /// Header fields, names lowercased. A repeated field (`Link`) keeps every value, in order.
    let headers: [String: [String]]
    let body: Data

    /// The first value of the header `name`, matched without case.
    func header(_ name: String) -> String? {
        headers[name.lowercased()]?.first
    }
}

/// Sends requests to an ACME authority and waits for each answer. Boundary: the network.
protocol ACMEHTTPTransporting: Sendable {
    /// A GET (`body` nil) or a POST of `body` as `application/jose+json`. Redirects are not followed.
    ///
    /// - Throws: `ACMEError.transport` when no answer came back.
    func send(url: URL, body: Data?) throws -> ACMEHTTPResponse
}

/// The ACME account key, which signs every request (ES256). Boundary: this Mac's Secure Enclave.
protocol ACMEAccountKey {
    /// The public half, which the account's JWK and the key authorization name.
    var publicKey: P256.Signing.PublicKey { get }
    /// The ECDSA P-256 SHA-256 signature of `data`.
    ///
    /// - Throws: when the key cannot be used.
    func signature(for data: Data) throws -> P256.Signing.ECDSASignature
}

/// The ACME account keys, one per directory. Boundary: the Secure Enclave and the key files.
protocol ACMEAccountKeyStoring: Sendable {
    /// The account key for `directoryURL`, made and stored the first time.
    ///
    /// - Throws: `ACMEError.storage` when the key cannot be read, trusted or made, and
    ///   `SecureEnclaveKey.KeyError.unavailableForCertificates` on a Mac without a Secure Enclave.
    func accountKey(for directoryURL: URL) throws -> any ACMEAccountKey
    /// The directory accepted the account of this key: whatever an earlier version kept for
    /// another account of the same directory is removed.
    func accountWorks(for directoryURL: URL)
}

/// Presents a TLS-ALPN-01 challenge certificate while one authorization is pending. Boundary: a loopback listener.
protocol ACMEChallengeServing: Sendable {
    /// Present `certificate` (DER) with `key` from now on, in place of any earlier one.
    ///
    /// - Throws: when the certificate cannot be served.
    @discardableResult
    func serve(certificate: [UInt8], key: P256.Signing.PrivateKey) throws -> UInt16
    /// Stop presenting it.
    func stop()
}

// MARK: - Certificate Transparency

/// One answer of a Certificate Transparency monitor, as the wire gave it.
struct CertificateLogResponse: Sendable, Equatable {
    let status: Int
    /// Header fields, names lowercased.
    let headers: [String: String]
    let body: Data

    /// The value of the header `name`, matched without case.
    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

/// Asks a Certificate Transparency monitor which certificates were logged for a hostname.
/// Boundary: the network (SSLMate's Cert Spotter API).
protocol CertificateLogFetching: Sendable {
    /// The issuances for `hostname`, wildcards that cover it included, logged after the issuance
    /// `cursor` names (from the first when nil).
    ///
    /// - Throws: `CertificateWatchError.transport` when no answer came back.
    func issuances(hostname: String, after cursor: String?) throws -> CertificateLogResponse
}
