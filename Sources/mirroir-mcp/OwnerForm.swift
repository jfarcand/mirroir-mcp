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
// ABOUTME: The forms of the owner's page: what each asks for, and the token that ties it to the browser signed in.
// ABOUTME: The token is made from the cookie, which no script and no other page can read, so nothing is kept for it.

import CryptoKit
import Foundation

/// A browser signed in as the owner, with its cookie's value.
struct OwnerSession: Sendable {
    let browser: OwnerBrowser
    let cookie: String
}

enum OwnerForm: Equatable, Sendable {
    /// Ask the Mac for a code.
    case signIn
    /// The code typed.
    case code
    case end(ShareID)
    case stopAll
    case signOut

    static let actionField = "action"
    static let shareField = "share"
    static let viewField = "view"
    static let tokenField = "token"

    /// What the form with these fields asks for.
    init?(_ fields: [String: String]) {
        switch fields[Self.actionField] {
        case "sign-in": self = .signIn
        case "code": self = .code
        case "end":
            guard let share = fields[Self.shareField].flatMap(ShareID.init(_:)) else { return nil }
            self = .end(share)
        case "stop-all": self = .stopAll
        case "sign-out": self = .signOut
        default: return nil
        }
    }

    private var name: String {
        switch self {
        case .signIn: return "sign-in"
        case .code: return "code"
        case .end: return "end"
        case .stopAll: return "stop-all"
        case .signOut: return "sign-out"
        }
    }

    /// The fields that ask for it. `session` is nil for the forms of a browser that is not signed in.
    func fields(session: OwnerSession?, view: String? = nil) -> [(String, String)] {
        var fields = [(Self.actionField, name)]
        if case .end(let share) = self { fields.append((Self.shareField, share.description)) }
        if let session { fields.append((Self.tokenField, token(for: session))) }
        if let view { fields.append((Self.viewField, view)) }
        return fields
    }

    /// Whether `fields` come from a page this Mac made for `session`, for this action on this share.
    func isProved(by fields: [String: String], session: OwnerSession) -> Bool {
        ServeToken.matches(presented: fields[Self.tokenField] ?? "", expected: token(for: session))
    }

    private func token(for session: OwnerSession) -> String {
        var subject = "mirroir owner form\n" + name
        if case .end(let share) = self { subject += "\n" + share.description }
        let code = HMAC<SHA256>.authenticationCode(for: Data(subject.utf8), using: SymmetricKey(data: Data(session.cookie.utf8)))
        return OAuthSecret.base64URL(Array(code))
    }
}
