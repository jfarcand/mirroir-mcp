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
// ABOUTME: The HTTP shapes every OAuth endpoint shares: JSON bodies, error bodies, no-store headers, form bodies, 405 and 429.
// ABOUTME: One place, so the token, revoke and metadata endpoints answer the same way for the same mistake.

import Foundation

/// Response and request helpers of the OAuth endpoints.
enum OAuthHTTP {

    /// The media type of every OAuth request body.
    static let formMediaType = "application/x-www-form-urlencoded"

    /// The realm of the `Basic` challenge a 401 `invalid_client` carries.
    static let basicChallenge = "Basic realm=\"mirroir\""

    /// Headers that keep a token response out of every cache (RFC 6749 §5.1).
    static let noStore: [String: String] = ["Cache-Control": "no-store", "Pragma": "no-cache"]

    /// `object` as a JSON response. Keys are sorted, slashes left unescaped.
    static func json(_ status: Int, _ object: [String: Any], headers: [String: String] = [:]) -> HTTPResponse {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data("{}".utf8)
        var response = HTTPResponse.json(status, body)
        response.headers.merge(headers) { _, given in given }
        return response
    }

    /// An error response (RFC 6749 §5.2): `{error, error_description}`,
    /// never cached. An `invalid_client` for a client that authenticated with
    /// `Authorization: Basic` is a 401 with a `Basic` challenge, as §5.2 requires.
    static func error(_ error: OAuthError, basicAttempted: Bool = false) -> HTTPResponse {
        var headers = noStore
        var status = error.status
        if error.code == .invalidClient, basicAttempted {
            status = 401
            headers["WWW-Authenticate"] = basicChallenge
        }
        return json(status, ["error": error.code.rawValue, "error_description": error.description], headers: headers)
    }

    /// 429 with `Retry-After`.
    static func rateLimited(retryAfter: Int) -> HTTPResponse {
        var headers = noStore
        headers["Retry-After"] = String(retryAfter)
        return json(429, ["error": "slow_down", "error_description": "Too many requests; try again later."],
                    headers: headers)
    }

    /// 413 for a body past `TimingConstants.oauthMaxBodyBytes`.
    static var bodyTooLarge: HTTPResponse {
        json(413, ["error": OAuthError.Code.invalidRequest.rawValue, "error_description": "The body is too large."],
             headers: noStore)
    }

    /// 405 naming the methods `allowed`.
    static func methodNotAllowed(_ allowed: [String]) -> HTTPResponse {
        .text(405, "Method not allowed.", headers: ["Allow": allowed.joined(separator: ", ")])
    }

    /// The fields of a form body. The body must be declared form-encoded.
    static func formFields(of request: HTTPRequest) -> Result<[String: String], OAuthError> {
        let mediaType = request.headers["content-type"]?
            .split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard mediaType == formMediaType else {
            return .failure(OAuthError(.invalidRequest, "The body must be \(formMediaType)."))
        }
        do {
            return .success(try URLFormCodec.decode(body: request.body))
        } catch {
            return .failure(OAuthError(.invalidRequest, error.localizedDescription))
        }
    }

    /// The first name in `fields` whose value holds a control character, if any.
    static func fieldWithControlCharacter(_ fields: [String: String]) -> String? {
        fields.keys.sorted().first { name in
            fields[name]?.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } ?? false
        }
    }
}
