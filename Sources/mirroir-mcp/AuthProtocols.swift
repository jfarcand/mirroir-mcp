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
// ABOUTME: The authorization boundary of `mirroir-mcp serve`: who issues tokens and who checks them.
// ABOUTME: Each seam is a protocol, so an external authorization server can stand in for the local one.

import Foundation
import HelperLib

/// The authorization server a protected listener names in its metadata.
/// The local server answers its own endpoints; an external provider answers
/// none and only lends its issuer.
protocol AuthorizationServing: Sendable {
    /// Exactly the issuer clients discover; the first `authorization_servers` entry.
    var issuer: URL { get }
    /// Every path it answers: what `owns(path:)` accepts, and nothing else.
    var paths: [String] { get }
    /// Whether `path` is one of its endpoints, judged from the request head alone.
    func owns(path: String) -> Bool
    /// Answer a request for one of its endpoints. Runs on the `.authorization`
    /// lane, never on the device queue.
    func respond(to request: HTTPRequest, peer: PeerAddress) -> HTTPResponse
}

/// Checks a bearer token for one resource. Called on the network queue
/// before any body byte is read, so it answers from local state only.
protocol AccessTokenVerifying: Sendable {
    /// Whether `bearer` is a live access token issued for `resource`.
    func verify(bearer: String, for resource: ResourceIdentifier) -> TokenVerdict
    /// What the owner lets the app of `grantID` do now.
    func rules(for grantID: String) -> CallerRules
    /// Run `hook` with the grant id whenever a grant is revoked, so live
    /// sessions opened under it can be closed.
    func onRevoke(_ hook: @escaping @Sendable (String) -> Void)
}

/// Opens the prompt's end of the local approval channel. Boundary: a Unix
/// socket in a directory only this Mac's user can open, answered by the
/// serve that owns the public listener.
protocol ApprovalChannelOpening: Sendable {
    /// Connect to serve.
    ///
    /// - Throws: `ApprovalSocketError` when no serve answers.
    func open() throws -> any ApprovalChannel
}

/// One connection of `mirroir-mcp auth approve` to serve. The connection is
/// the wait: serve ends the wait when it closes.
protocol ApprovalChannel: Sendable {
    /// - Throws: `ApprovalSocketError` when the line could not be written.
    func send(_ request: ApprovalRequest) throws
    /// The next reply, waited for. Nil once serve closed the channel.
    ///
    /// - Throws: `ApprovalSocketError` for a line that is not a reply.
    func receive() throws -> ApprovalReply?
    func close()
}

/// Reads a client metadata document, the JSON an `https` client id names.
/// Boundary: an outbound HTTPS request to an address the request's sender
/// chose. Called on the `.authorization` lane only after the owner approved,
/// and blocks at most `TimingConstants.oauthMetadataFetchTimeoutSeconds`.
protocol ClientMetadataFetching: Sendable {
    /// Fetch the document at `url`.
    func fetch(_ url: URL) -> ClientMetadataFetch
}

/// How a metadata document fetch ended.
enum ClientMetadataFetch: Equatable, Sendable {
    /// The document's bytes, and how long it says it may be cached, if it says.
    case document(Data, maxAge: TimeInterval?)
    /// The document may not be used: a non-public address, a redirect, an
    /// error status or an oversized body. The reason never quotes the body.
    case refused(String)
    /// The host could not be reached or failed (transport error, timeout,
    /// 5xx); a document already stored keeps serving.
    case unreachable(String)
}
