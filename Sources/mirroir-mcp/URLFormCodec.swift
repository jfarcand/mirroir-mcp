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
// ABOUTME: Decodes query strings and application/x-www-form-urlencoded bodies into a name-to-value map, and encodes values and form bodies.
// ABOUTME: `+` is a space, escapes are percent-decoded as UTF-8, and a name sent twice refuses the whole form.

import Foundation

/// The URL-encoded form OAuth requests arrive in: a query string on
/// `/oauth/authorize`, a request body on the token endpoint. A parameter
/// whose meaning the server decides on must never be readable two ways, so
/// a name that appears twice refuses the form instead of one value winning.
enum URLFormCodec {

    /// Why a form was refused.
    enum DecodeError: LocalizedError, Equatable {
        /// The same name appears more than once.
        case duplicateName(String)
        /// A `%` escape is malformed, or the decoded bytes are not UTF-8.
        case malformedEncoding

        var errorDescription: String? {
            switch self {
            case .duplicateName(let name): return "The parameter \(name) was sent more than once."
            case .malformedEncoding: return "The form holds a malformed percent escape."
            }
        }
    }

    /// Decode `text`, a query string without its `?` or a form body. Empty
    /// pairs (`a=1&&b=2`) are skipped; a name with no `=` has the empty value.
    ///
    /// - Throws: `DecodeError` for a repeated name or a malformed escape.
    static func decode(_ text: String) throws -> [String: String] {
        var fields: [String: String] = [:]
        for pair in text.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = try component(parts[0])
            let value = parts.count > 1 ? try component(parts[1]) : ""
            guard fields[name] == nil else { throw DecodeError.duplicateName(name) }
            fields[name] = value
        }
        return fields
    }

    /// Decode a form body, which must be UTF-8.
    ///
    /// - Throws: `DecodeError.malformedEncoding` when the body is not UTF-8,
    ///   and whatever `decode(_:)` throws.
    static func decode(body: Data) throws -> [String: String] {
        guard let text = String(data: body, encoding: .utf8) else { throw DecodeError.malformedEncoding }
        return try decode(text)
    }

    /// RFC 3986's unreserved characters: the only ones `encode(_:)` leaves as they are.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// `value` with every character but the unreserved ones percent-encoded as
    /// UTF-8, ready for a query string, a form body or a Basic credential.
    /// Empty when the text holds no encodable UTF-8, so nothing is ever sent unencoded.
    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    /// An `application/x-www-form-urlencoded` body of `fields`, in their order: each name and
    /// value through `encode(_:)`, a space written as `+`, pairs joined with `&`.
    static func encodeForm(_ fields: [(name: String, value: String)]) -> String {
        fields.map { "\(formComponent($0.name))=\(formComponent($0.value))" }.joined(separator: "&")
    }

    /// `encode(_:)` writes a space as `%20` and escapes a literal `+`, so every `%20` is a space.
    private static func formComponent(_ text: String) -> String {
        encode(text).replacingOccurrences(of: "%20", with: "+")
    }

    /// One name or value: `+` becomes a space first, so an escaped `%2B`
    /// still decodes to a plus.
    private static func component(_ raw: Substring) throws -> String {
        let spaced = raw.replacingOccurrences(of: "+", with: " ")
        guard let decoded = spaced.removingPercentEncoding else { throw DecodeError.malformedEncoding }
        return decoded
    }
}
