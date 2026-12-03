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

/// The authorization server a protected listener names in its metadata.
/// The local server answers its own endpoints; an external provider answers
/// none and only lends its issuer.
protocol AuthorizationServing: Sendable {
    /// Exactly the issuer clients discover; the first `authorization_servers` entry.
    var issuer: URL { get }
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
    /// Run `hook` with the grant id whenever a grant is revoked, so live
    /// sessions opened under it can be closed.
    func onRevoke(_ hook: @escaping @Sendable (String) -> Void)
}

/// Proves that the person at `/oauth/authorize` is the owner. The local
/// implementation asks for the owner key; another could ask for something else.
protocol OwnerAuthenticating: Sendable {
    /// The fields the authorize page asks the owner to fill in.
    var formFields: [OwnerFormField] { get }
    /// Judge the submitted form fields. Runs on the `.authorization` lane, so
    /// it must answer without waiting out a failure delay.
    func authenticate(_ fields: [String: String], peer: PeerAddress) -> OwnerAuthentication
}

/// One secret field of the owner's part of the authorize form.
struct OwnerFormField: Equatable, Sendable {
    /// The form field name.
    let name: String
    /// What the page calls it.
    let label: String
    /// The HTML `autocomplete` token, so a password manager can fill it.
    let autocomplete: String
}

/// The verdict on an owner's proof.
enum OwnerAuthentication: Equatable, Sendable {
    case owner
    case refused
    /// Too many recent failures: try again after `retryAfter` seconds.
    case throttled(retryAfter: Int)
    /// No proof can succeed until the owner sets one up; names the fix.
    case unavailable(String)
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
