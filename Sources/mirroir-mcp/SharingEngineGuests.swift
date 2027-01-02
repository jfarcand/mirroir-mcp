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
// ABOUTME: The way in for a guest: Continue on a link, the code typed, and what a browser that comes back is told.
// ABOUTME: Decides from hashes only. A link that is refused is told apart for the owner's figures, never for the visitor.

import Foundation
import HelperLib

extension SharingEngine {

    /// What a browser that types a code gets.
    enum CodeAnswer: Equatable, Sendable {
        /// It is let in; its cookie has this value, which is not kept.
        case letIn(cookie: String)
        case standing(GuestStanding)
    }

    /// What a browser is to this Mac, from its admission cookie.
    enum Visitor: Equatable, Sendable {
        /// It may watch, unless the share ends first.
        case guest(GuestIdentity, name: String, endsAt: Date)
        /// It was let in to a share that is over.
        case ended(ShareID)
        case unknown

        /// The share that let it in.
        var share: ShareID? {
            switch self {
            case .guest(let guest, _, _): return guest.share
            case .ended(let share): return share
            case .unknown: return nil
            }
        }
    }

    /// Who presents the admission cookie value `cookie`.
    func visitor(presenting cookie: String?) -> Visitor {
        guard let cookie else { return .unknown }
        let hash = OAuthSecret.hash(cookie)
        if let share = registry.share(forBrowser: hash), let admission = share.admission {
            return .guest(GuestIdentity(share: share.id, admission: admission.id), name: share.name, endsAt: share.endsAt)
        }
        return (log.endedShare(forBrowser: hash)?.id ?? registry.overdueShare(forBrowser: hash)).map { .ended($0) } ?? .unknown
    }

    /// The share the link with this token belongs to, live or over.
    func share(ofLink token: String) -> ShareID? {
        let hash = OAuthSecret.hash(token)
        return registry.share(forLink: hash)?.id ?? log.endedShare(forLink: hash)?.id
    }

    /// A browser pressed Continue on the link with this token. `browser` is the value of its own waiting cookie.
    func ask(link token: String, browser: String, label: String, address: String) -> GuestStanding {
        ask(linkHash: OAuthSecret.hash(token), browserHash: OAuthSecret.hash(browser), label: label, address: address)
    }

    /// What the page of a waiting browser shows. Loading it changes nothing.
    func standing(ofWaiting browser: String) -> GuestStanding { desk.standing(of: OAuthSecret.hash(browser)) }

    /// A waiting browser sent `typed`.
    func submit(browser: String, typed: String, label: String, address: String) -> CodeAnswer {
        let browserHash = OAuthSecret.hash(browser)
        switch desk.submit(browserHash: browserHash, typed: typed) {
        case .matched(let share, let link, let reported):
            let cookie = OAuthSecret.base64URL(OAuthSecret.randomBytes(TimingConstants.oauthApprovalBrowserBytes))
            do {
                _ = try admit(browserHash: OAuthSecret.hash(cookie), label: reported, link: link, to: share)
                return .letIn(cookie: cookie)
            } catch {
                // The share ended meanwhile, or nothing could be saved: nobody is let in.
                DebugLog.persist("sharing", "a guest could not be let in: \(error)")
                changed()
                return .standing(.none)
            }
        case .wrong(let share):
            noteWrongCode(share)
            guard case .waiting(let mark, _) = desk.standing(of: browserHash) else {
                return .standing(desk.standing(of: browserHash))
            }
            return .standing(.waiting(mark: mark, wrongCode: true))
        case .tooMany(let share, let link):
            noteWrongCode(share)
            cancel(link, of: share)
            return .standing(.tooManyWrongCodes)
        case .asleep(_, let link):
            let standing = ask(linkHash: link, browserHash: browserHash, label: label, address: address)
            // Its mark and its code are new. What was typed is not counted: it could not be right any more.
            guard case .waiting(let mark, _) = standing, !typed.isEmpty else { return .standing(standing) }
            return .standing(.waiting(mark: mark, wrongCode: true))
        case .notWaiting:
            return .standing(desk.standing(of: browserHash))
        }
    }

    /// The owner refuses the request `id`. Its link is cancelled; the share
    /// stays. False when that request no longer waits.
    func refuse(_ id: UUID) -> Bool {
        guard let (share, link) = desk.refuse(id) else { return false }
        if let live = registry.share(share) { log.add(.refused, to: live) }
        cancel(link, of: share)
        return true
    }

    private func ask(linkHash: String, browserHash: String, label: String, address: String) -> GuestStanding {
        guard let share = registry.share(forLink: linkHash) else {
            if let over = log.endedShare(forLink: linkHash) { log.countRefused(over.id) }
            return .none
        }
        guard ShareRules.canAdmit(link: linkHash, of: share, at: now()) else {
            log.countRefused(share.id)
            return .none
        }
        let label = TerminalText.clean(label, max: TimingConstants.sharingMaxNameCharacters)
        switch desk.ask(share: share.id, link: linkHash, browserHash: browserHash, label: label, address: address) {
        case .waits(let isNew):
            if isNew {
                log.add(.linkOpened, to: share)
                changed()
            }
            return desk.standing(of: browserHash)
        case .twoBrowsers:
            log.add(.twoBrowsers, to: share)
            cancel(linkHash, of: share.id)
            return .twoBrowsers
        case .linkIsDead:
            log.countRefused(share.id)
            return .none
        }
    }

    private func noteWrongCode(_ share: ShareID) {
        if let live = registry.share(share) { log.add(.wrongCode, to: live) }
        changed()
    }

    /// Cancel a link for good. The desk already refuses it, so a save that
    /// fails only matters after a restart.
    private func cancel(_ link: String, of share: ShareID) {
        do {
            try registry.cancelLink(link, of: share)
        } catch {
            DebugLog.persist("sharing", "a cancelled link could not be saved: \(error)")
        }
        changed()
    }
}
