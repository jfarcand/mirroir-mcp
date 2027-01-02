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
// ABOUTME: The JSON lines of share.sock, through which the app, the terminal and the commands see and change sharing.
// ABOUTME: A code or a link is only in the answer to whoever asked for it on this Mac; the list holds neither.

import Foundation

/// What a connection asks, in its one line. `watch`, `admit` and `signIns` stay open.
enum ShareRequest: Codable, Equatable, Sendable {
    /// Send the list now, and each time it changes.
    case watch
    /// Show the mark and the code of whoever waits for this share. The code works while this stays open.
    case admit(ShareID)
    /// Show the codes of the browsers that ask to sign in as the owner. They work while this stays open.
    case signIns
    /// Send the list once.
    case list
    /// Send what happened with this share, once.
    case events(ShareID)
    case share(name: String, seconds: Int)
    case newLink(ShareID)
    case moreTime(ShareID, seconds: Int)
    case end(ShareID)
    case endAll
    /// Refuse the guest's request with this id.
    case refuse(UUID)
    /// Refuse the sign-in with this id.
    case refuseSignIn(UUID)
    /// Sign out a browser signed in as the owner.
    case signOut(UUID)
    case signOutAll
}

/// A browser signed in as the owner, as it is shown.
struct SignedInBrowser: Codable, Equatable, Sendable {
    let id: UUID
    let label: String
    let signedInAt: Date
    let lastUsedAt: Date
    let lapsesAt: Date

    init(_ browser: OwnerBrowser) {
        id = browser.id
        label = browser.label
        signedInAt = browser.signedInAt
        lastUsedAt = browser.lastUsedAt
        lapsesAt = browser.lapsesAt
    }
}

/// Everything the Mac shows of sharing.
struct SharingView: Codable, Equatable, Sendable {
    let list: SharingList
    /// Browsers that ask to sign in as the owner.
    let signIns: [OwnerSignInWaiting]
    let browsers: [SignedInBrowser]
    /// The address of the sharing page; nil without serve.
    let page: String?

    /// Whether something other than the time it was drawn differs.
    func differs(from other: SharingView?) -> Bool {
        guard let other else { return true }
        return list.shares != other.list.shares || list.ended != other.list.ended || signIns != other.signIns
            || browsers != other.browsers || list.isUnreadable != other.list.isUnreadable
    }
}

/// What an `admit` connection shows.
struct ShownGuestCode: Codable, Equatable, Sendable {
    let waiting: GuestWaiting
    let mark: String
    /// As it is read out.
    let code: String
    let wrongCodes: Int
}

/// What a `signIns` connection shows.
struct ShownSignIn: Codable, Equatable, Sendable {
    let waiting: OwnerSignInWaiting
    /// As it is typed.
    let code: String
}

enum ShareReply: Codable, Equatable, Sendable {
    case view(SharingView)
    /// Who waits for the share, or nil for nobody. Sent at once, and each time it changes.
    case admission(ShownGuestCode?)
    case signIns([ShownSignIn])
    /// Oldest first, and since when its page is open now.
    case events([ShareEvent], connectedSince: Date?)
    /// The link, shown this once.
    case link(name: String, url: String, endsAt: Date)
    case moreTime(name: String, endsAt: Date)
    case ended(ShareEndResult)
    case done
    /// The share, the request or the browser is not there any more.
    case gone
    /// It was not done; the text says what to do.
    case refused(String)
    /// Too many connections are open.
    case busy
}
