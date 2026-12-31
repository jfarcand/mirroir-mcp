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
// ABOUTME: Whether open_url may open a URL: while apps are restricted, only web pages, since a deep link opens an app.
// ABOUTME: A deep link names no app the way blockedApps and driving.allowedApps do, so it cannot be checked against them.

import Foundation

extension PermissionPolicy {

    /// The URL schemes Safari opens as pages, staying in Safari.
    public static let webSchemes: Set<String> = ["http", "https"]

    /// The scheme `text` starts with, lowercased, read by its grammar (RFC 3986:
    /// a letter, then letters, digits, "+", "-" or ".", then ":"), or nil. Read
    /// by hand, not by a URL parser: a deep link a parser refuses (a space in
    /// its query) still opens its app from Safari's address bar.
    static func scheme(of text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let candidate = trimmed[..<colon]
        guard let first = candidate.unicodeScalars.first, CharacterSet.letters.contains(first),
              candidate.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0)
                  || "+-.".unicodeScalars.contains($0)) }) else { return nil }
        return candidate.lowercased()
    }

    /// Whether `url` may be opened. Without `blockedApps`, `askApps` or driving mode any
    /// URL may. With one of them, only a web page: any other scheme is a deep link
    /// that hands the phone to an app, which cannot be named here to check.
    /// Text with no scheme stays in Safari, which reads it as an address or a
    /// search.
    public func checkURLOpen(_ url: String) -> PermissionDecision {
        guard restrictsApps else { return .allowed }
        if let refusal = callerDenial(url: url) { return refusal }
        guard let scheme = Self.scheme(of: url), !Self.webSchemes.contains(scheme) else { return .allowed }
        return .denied(reason:
            "'\(url)' is a link that opens an app, not a web page. While some apps are kept closed, "
            + "open_url opens only http and https URLs: the app a link opens cannot be checked against those "
            + "lists. Open the app with launch_app instead. " + AgentInstruction.userDecides)
    }
}
