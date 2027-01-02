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
// ABOUTME: Signs browsers in as the owner for the sharing page: the desk where they wait and the store of those signed in.
// ABOUTME: The page holds the browser's side only, so nothing that answers a browser can read a code.

import Foundation
import HelperLib

final class OwnerSignIn: Sendable {

    /// What the sharing page may do.
    struct BrowserSide: Sendable {
        fileprivate let signIn: OwnerSignIn

        /// What a typed code did.
        enum Answer: Equatable, Sendable {
            /// The browser is signed in; its cookie has this value, which is not kept.
            case signedIn(cookie: String)
            case wrongCode
            /// Start again: it waited too long, was refused, or had too many wrong codes.
            case over
            /// It does not wait here.
            case none
            /// The sign-in could not be saved.
            case notSaved
        }

        /// A browser pressed Sign in. `waiting` is the value of its waiting cookie. False when there is no place.
        func ask(waiting: String, label: String, address: String) -> Bool {
            signIn.ask(waiting: waiting, label: label, address: address)
        }

        func standing(of waiting: String) -> OwnerSignInDesk.Standing {
            signIn.desk.standing(of: OAuthSecret.hash(waiting))
        }

        func submit(waiting: String, typed: String) -> Answer { signIn.submit(waiting: waiting, typed: typed) }

        /// The browser signed in with the cookie value `cookie`.
        func browser(presenting cookie: String) -> OwnerBrowser? { signIn.store.browser(presenting: cookie) }

        /// Whether a browser is signed in with the cookie value `cookie`. It is not counted as a use, and touches no file.
        func knows(_ cookie: String) -> Bool { signIn.store.knows(cookie) }

        /// Every browser signed in, the last used first.
        func all() -> [OwnerBrowser] { signIn.store.all() }

        /// Sign out the browser that presents `cookie`, and no other.
        ///
        /// - Throws: as `OwnerBrowserStore.signOut`.
        func signOut(presenting cookie: String) throws {
            guard let browser = signIn.store.browser(presenting: cookie) else { return }
            defer { signIn.changed() }
            try signIn.store.signOut(browser.id)
        }
    }

    let desk: OwnerSignInDesk
    let store: OwnerBrowserStore
    private let changed: @Sendable () -> Void

    /// - Parameter changed: Run after who waits or who is signed in may have changed.
    init(desk: OwnerSignInDesk = OwnerSignInDesk(), store: OwnerBrowserStore, changed: @escaping @Sendable () -> Void) {
        self.desk = desk
        self.store = store
        self.changed = changed
    }

    var browser: BrowserSide { BrowserSide(signIn: self) }

    /// Once a second: forget who waited too long, and see who was signed out by another process.
    func tick() {
        store.noticeExternalChanges()
        if desk.tick() { changed() }
    }

    func refuse(_ id: UUID) -> Bool {
        defer { changed() }
        return desk.refuse(id)
    }

    private func ask(waiting: String, label: String, address: String) -> Bool {
        defer { changed() }
        return desk.ask(browserHash: OAuthSecret.hash(waiting),
                        label: TerminalText.clean(label, max: TimingConstants.sharingMaxNameCharacters), address: address)
    }

    private func submit(waiting: String, typed: String) -> BrowserSide.Answer {
        defer { changed() }
        switch desk.submit(browserHash: OAuthSecret.hash(waiting), typed: typed) {
        case .matched(let browser):
            do {
                return .signedIn(cookie: try store.signIn(label: browser))
            } catch {
                DebugLog.persist("sharing", "a sign-in could not be saved: \(error)")
                return .notSaved
            }
        case .wrong: return .wrongCode
        case .over: return .over
        case .none: return .none
        }
    }
}
