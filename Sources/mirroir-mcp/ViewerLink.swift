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
// ABOUTME: The one-time link that opens the viewer page already connected: made on this Mac, good for a minute, used once.
// ABOUTME: Its code is signed with the serve token and never contains it, and rides in the URL's fragment, which no request sends.

import CryptoKit
import Foundation
import HelperLib

/// Makes and checks the code of a viewer link. The menu bar app and the
/// `viewer` command make one; the running serve, which reads the same token
/// file, checks it. Only a process that can read that file can make one.
enum ViewerLink {

    /// How long a code can be used.
    static let validSeconds: TimeInterval = 60

    /// The fragment the page reads: `#link=<code>`.
    static let fragmentKey = "link"

    /// Random bytes in a code, so each is its own.
    private static let nonceBytes = 16

    /// What the signature covers besides the code, so it signs nothing else.
    private static let purpose = "mirroir-viewer-link:"

    /// A code the serve that holds `serveToken` takes once, until `validSeconds` from `now`.
    static func code(serveToken: String, now: Date = Date()) -> String {
        let expiry = Int(now.timeIntervalSince1970 + validSeconds)
        let claim = "\(expiry).\(OAuthSecret.base64URL(OAuthSecret.randomBytes(nonceBytes)))"
        return claim + "." + signature(of: claim, serveToken: serveToken)
    }

    /// When `code` expires, or nil when it is not signed with `serveToken`,
    /// has expired, or claims to last longer than a code may.
    static func expiry(of code: String, serveToken: String, now: Date) -> Date? {
        let parts = code.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let seconds = Int(parts[0]) else { return nil }
        let claim = parts[0] + "." + parts[1]
        guard ServeToken.matches(presented: parts[2], expected: signature(of: claim, serveToken: serveToken)) else {
            return nil
        }
        let expiry = Date(timeIntervalSince1970: TimeInterval(seconds))
        return expiry > now && expiry <= now.addingTimeInterval(validSeconds) ? expiry : nil
    }

    /// `page` with a fresh code. A fragment stays in the browser: it is in no request, log or referrer.
    static func url(page: String, serveToken: String, now: Date = Date()) -> String {
        "\(page)#\(fragmentKey)=\(code(serveToken: serveToken, now: now))"
    }

    private static func signature(of claim: String, serveToken: String) -> String {
        OAuthSecret.base64URL(HMAC<SHA256>.authenticationCode(
            for: Data((purpose + claim).utf8), using: SymmetricKey(data: Data(serveToken.utf8))))
    }
}

/// The viewer page the installed agent serves.
struct ViewerPage: Equatable, Sendable {
    /// `http://127.0.0.1:<port>/`.
    let address: String
    /// The file that holds the serve token.
    let tokenFile: String

    /// The page of the agent whose plist is at `plistPath`: its own options, or serve's defaults.
    static func installed(plistPath: String) -> ViewerPage {
        let arguments = DoctorViewerCheck.agentArguments(plistPath: plistPath) ?? []
        func value(of flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        return ViewerPage(address: address(port: value(of: "--viewer-port") ?? String(EnvConfig.viewerPort)),
                          tokenFile: value(of: "--token-file") ?? ServeToken.defaultPath)
    }

    static func address(port: String) -> String { "http://\(LoopbackListener.host):\(port)/" }

    /// The page's address with a one-time code.
    ///
    /// - Throws: `PrivateFile.LoadError` when the token file cannot be used.
    func link(at page: String? = nil, now: Date = Date()) throws -> String {
        ViewerLink.url(page: page ?? address, serveToken: try ServeToken.load(path: tokenFile), now: now)
    }

    /// What the menu opens: the link, or the bare page, which asks on the Mac, when the token cannot be read.
    func linkOrAddress() -> String {
        do { return try link() } catch {
            DebugLog.persist("viewer", "no one-time link: \(error.localizedDescription)")
            return address
        }
    }
}
