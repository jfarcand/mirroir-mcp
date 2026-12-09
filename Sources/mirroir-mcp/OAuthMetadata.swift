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
// ABOUTME: The two well-known documents a client discovers mirroir's OAuth through (RFC 8414 and RFC 9728), and their paths.
// ABOUTME: Advertises only what the server answers: PKCE S256, iss on redirects, DCR, CIMD and client credentials.

import Foundation

/// Authorization-server metadata and protected-resource metadata. The issuer
/// is the public URL itself (no path, no trailing slash), so a client's check
/// that `issuer` equals the URL it discovered from holds.
enum OAuthMetadata {

    /// RFC 8414 §3: the issuer has no path, so the document sits at the root.
    static let authorizationServerPath = "/.well-known/oauth-authorization-server"
    /// RFC 9728 §3: the root document, and the prefix of each path-inserted one.
    static let protectedResourcePath = "/.well-known/oauth-protected-resource"

    static let authorizePath = "/oauth/authorize"
    /// The page a stored authorization request waits on, with its code.
    static let approvalPath = authorizePath + "/pending"
    static let tokenPath = "/oauth/token"
    static let revokePath = "/oauth/revoke"
    static let registerPath = "/oauth/register"

    /// What `resource_name` says.
    static let resourceName = "mirroir"

    /// How long a client may cache a well-known document, in seconds.
    static let cacheSeconds = 300

    /// The MCP extension that lets an owner-made machine client get a token
    /// with `client_credentials` (SEP-1046). Servers that accept it name it
    /// under `capabilities.extensions` in `server/discover`.
    static let clientCredentialsExtension = "io.modelcontextprotocol/oauth-client-credentials"

    /// The path-inserted metadata path of `resource` (RFC 9728 §3.1), e.g.
    /// `/.well-known/oauth-protected-resource/mcp`; the root path for a
    /// resource with no path.
    static func protectedResourcePath(for resource: ResourceIdentifier) -> String {
        protectedResourcePath + (resource.url?.path ?? "")
    }

    /// The absolute URL of `resource`'s metadata, the `resource_metadata` of its 401.
    static func protectedResourceURL(for resource: ResourceIdentifier) -> URL? {
        guard let url = resource.url, let scheme = url.scheme, let host = url.host else { return nil }
        let port = url.port.map { ":\($0)" } ?? ""
        return URL(string: "\(scheme)://\(host)\(port)\(protectedResourcePath(for: resource))")
    }

    /// RFC 8414 metadata of the issuer `issuer`, which serves `resources`.
    static func authorizationServer(issuer: String, resources: [ProtectedResource]) -> [String: Any] {
        let clientAuth = TokenEndpointAuthMethod.allCases.map(\.rawValue)
        return [
            "issuer": issuer,
            "authorization_endpoint": issuer + authorizePath,
            "token_endpoint": issuer + tokenPath,
            "revocation_endpoint": issuer + revokePath,
            "registration_endpoint": issuer + registerPath,
            "response_types_supported": ["code"],
            "response_modes_supported": ["query"],
            "grant_types_supported": OAuthGrantType.allCases.map(\.rawValue),
            "token_endpoint_auth_methods_supported": clientAuth,
            "revocation_endpoint_auth_methods_supported": clientAuth,
            "code_challenge_methods_supported": [PKCE.method],
            "scopes_supported": resources.map(\.scope) + [OAuthScope.offlineAccess],
            "authorization_response_iss_parameter_supported": true,
            "client_id_metadata_document_supported": true,
        ]
    }

    /// RFC 9728 metadata of `resource`. `offline_access` is not listed: it is
    /// an authorization-server matter, and the 2026-07-28 MCP revision says a
    /// resource should not advertise it.
    static func protectedResource(_ resource: ProtectedResource, issuer: String) -> [String: Any] {
        [
            "resource": resource.identifier.canonical,
            "authorization_servers": [issuer],
            "scopes_supported": [resource.scope],
            "bearer_methods_supported": ["header"],
            "resource_name": resourceName,
        ]
    }
}
