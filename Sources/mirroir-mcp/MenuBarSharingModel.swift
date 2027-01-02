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
// ABOUTME: Who the iPhone is shared with, as mirroir.app's menu shows it: rows, notices, and what a window shows of a request.
// ABOUTME: Pure. Each action names a share or a request by its id, so a list that changes under the pointer acts on nobody else.

import Foundation
import HelperLib

/// What the menu knows of sharing.
struct MenuBarSharingFacts: Equatable, Sendable {
    /// What an End did that the list does not say.
    enum Said: Equatable, Sendable {
        case everyoneEnded(asked: String?, wasUnreadable: Bool)
        case stillClosing(name: String?)
    }

    /// The list; nil while nobody has answered yet.
    var view: SharingView?
    /// Why there is no list.
    enum Problem: Equatable, Sendable {
        case unreadable(String)
        /// The agent answers, and has no place for one more.
        case busy

        var title: String { self == .busy ? MenuBarSharingText.busyTitle : MenuBarSharingText.unreadableTitle }
        var text: String {
            switch self {
            case .unreadable(let why): return why
            case .busy: return SharingText.busy
            }
        }
    }
    var problem: Problem?
    var said: Said?
    /// Why the last action was not done, until the next one.
    var failure: String?
    /// Whether the window that shows a guest's code is open: no other code may be on screen then.
    var isLettingIn = false

    var shares: [SharedWith] { view?.list.shares ?? [] }
    /// The ends that a restart of the agent would undo.
    var unsaved: [SharedWith] { shares.filter(\.isOver) }
}

/// What a sharing item, button or notice does.
enum MenuBarSharingAction: Equatable, Sendable {
    case share
    /// Open the Sharing window, on one share when it is named.
    case manage(ShareID?)
    case moreTime(ShareID)
    case newLink(ShareID)
    case letIn(ShareID)
    case end(ShareID)
    case stopAll
    case showSignIn
    case showFolder
    /// The notice was read.
    case dismiss
}

enum MenuBarSharingModel {

    /// The guests named in the menu; the others are in the Sharing window.
    static let mostRows = 5

    typealias Clock = SharingText.Clock
    typealias Text = MenuBarSharingText

    // MARK: - The menu

    static func items(_ facts: MenuBarSharingFacts, _ clock: Clock) -> [MenuBarItem] {
        var items: [MenuBarItem] = []
        let shares = facts.shares
        if !shares.isEmpty {
            items.append(.heading(Text.sharedWith))
            items += shares.prefix(mostRows).map { .person(person($0, clock)) }
            if shares.count > mostRows { items.append(command(Text.allGuests(shares.count), .manage(nil))) }
        }
        items += [command(Text.share, .share), command(Text.manage, .manage(nil))]
        if !shares.isEmpty || facts.view?.list.isUnreadable == true { items.append(command(Text.stopAll, .stopAll)) }
        return items
    }

    private static func command(_ title: String, _ action: MenuBarSharingAction) -> MenuBarItem {
        .command(title: title, subtitle: nil, key: "", action: .sharing(action))
    }

    private static func person(_ share: SharedWith, _ clock: Clock) -> MenuBarItem.Person {
        var groups: [[MenuBarItem.Person.Command]] = []
        if share.isOver {
            groups = [[.init(title: Text.details, action: .sharing(.manage(share.id)))],
                      [.init(title: Text.endAgain, action: .sharing(.end(share.id)))]]
        } else {
            if share.waiting != nil { groups.append([.init(title: Text.checkAndLetIn, action: .sharing(.letIn(share.id)))]) }
            groups.append([.init(title: Text.details, action: .sharing(.manage(share.id))),
                           .init(title: Text.moreTime, action: .sharing(.moreTime(share.id))),
                           .init(title: Text.newLink, action: .sharing(.newLink(share.id)))])
            groups.append([.init(title: Text.end(share.name), action: .sharing(.end(share.id)))])
        }
        let browser = share.browser.map { Text.asReported($0) }
        return .init(name: share.name, detail: Text.row(share, clock),
                     facts: [Text.now(share, clock), browser].compactMap { $0 }, groups: groups)
    }

    // MARK: - Notices

    /// What waits for the owner. An end that could come back is first, and no other state of mirroir hides it.
    static func notices(_ facts: MenuBarSharingFacts) -> [MenuBarItem.Notice] {
        var notices: [MenuBarItem.Notice] = []
        // One notice, however many there are. To save one of them is to save them all.
        if let first = facts.unsaved.first {
            let names = facts.unsaved.map(\.name)
            notices.append(.init(
                kind: .problem, title: names.count == 1 ? Text.comesBackTitle(first.name) : Text.comeBackTitle(names.count),
                text: names.count == 1 ? Text.comesBackText(first.name) : Text.comeBackText(names),
                button: Text.endAgain, action: .sharing(.end(first.id)),
                second: .init(title: Text.showFolder, action: .sharing(.showFolder))))
        }
        switch facts.said {
        case .everyoneEnded(let name, let wasUnreadable):
            notices.append(.init(kind: .problem, title: Text.everyoneTitle, text: Text.everyoneText(name, wasUnreadable: wasUnreadable),
                                 button: Text.seeWho, action: .sharing(.manage(nil))))
        case .stillClosing(let name):
            notices.append(.init(kind: .problem, title: Text.closingTitle(name), text: Text.closingText,
                                 button: MenuBarText.done, action: .sharing(.dismiss)))
        case nil: break
        }
        if facts.view?.list.isUnreadable == true {
            notices.append(.init(kind: .problem, title: Text.unreadableTitle, text: Text.unreadableText,
                                 button: Text.stopAll, action: .sharing(.stopAll)))
        } else if let problem = facts.problem {
            notices.append(.init(kind: .problem, title: problem.title, text: problem.text,
                                 button: MenuBarText.copyDetails, action: .copyAddress(problem.text)))
        }
        if let failure = facts.failure {
            notices.append(.init(kind: .problem, title: MenuBarText.failed, text: failure,
                                 button: MenuBarText.done, action: .sharing(.dismiss)))
        }
        notices += facts.shares.compactMap { share in
            guard let waiting = share.waiting else { return nil }
            return .init(kind: .request, title: Text.openedTitle(share.name),
                         text: Text.openedText(share.name, browser: waiting.browser),
                         button: Text.checkAndLetIn, action: .sharing(.letIn(share.id)))
        }
        if let asks = facts.view?.signIns, let last = asks.max(by: { $0.since < $1.since }) {
            notices.append(.init(kind: .request, title: Text.signInTitle(asks.count), text: Text.signInText(browser: last.browser),
                                 button: MenuBarText.showCode, action: .sharing(.showSignIn)))
        }
        return notices
    }

    // MARK: - Sharing

    /// What keeps a guest from reaching this Mac; nil when nothing known does.
    static func obstacle(_ facts: MenuBarFacts) -> MenuBarSharing.Page? {
        if facts.relayOn {
            // Serve goes on answering on this Mac while the relay lets nobody through.
            if facts.pairingLoss != nil { return .notReady(Text.notPaired) }
            if !facts.alarms.isEmpty { return .notReady(Text.alarmOpen) }
        }
        // Serve answers with its public address: guests reach it, by the relay or otherwise.
        if facts.sharing.view?.page != nil { return nil }
        if facts.agentOutdated { return .notReady(Text.agentTooOld) }
        return facts.relayOn ? .notReady(Text.notReachable) : .relayOff
    }

    /// Who can watch again as soon as guests reach this Mac.
    static func watchAgain(_ facts: MenuBarSharingFacts) -> [String] {
        facts.shares.filter { !$0.isOver && $0.admittedAt != nil }.map(\.name)
    }

    /// Whether `action` restarts the agent, which alone remembers an end that is on no disk.
    static func restartsAgent(_ action: MenuBarAction) -> Bool {
        switch action {
        case .setRelay, .updateAgent, .installUpdate, .pair, .pairAgain: return true
        default: return false
        }
    }

    // MARK: - Notifications

    /// What started to wait for the owner.
    enum Title: Equatable, Sendable {
        case guest(String)
        case signIn(String)
    }

    /// The titles to post. Anyone can ask to sign in, so those never take a guest's place.
    struct Titles {
        private var guests: [String] = []
        private var signIn: String?

        mutating func add(_ title: Title) {
            switch title {
            case .guest(let text): if !guests.contains(text) { guests.append(text) }
            case .signIn(let text): signIn = text
            }
        }

        mutating func next() -> String? {
            guard guests.isEmpty else { return guests.removeFirst() }
            defer { signIn = nil }
            return signIn
        }
    }

    // MARK: - Letting somebody in

    /// What the Let in window shows.
    enum Admission: Equatable {
        case asking
        /// The only state with a code.
        case waiting(ShownGuestCode)
        /// Another request than the one the window showed: the mark must be checked again, so no code shows.
        case another(UUID)
        case letIn
        case twoBrowsers([GuestWaiting])
        case tooManyWrongCodes
        case refused
        /// Nobody waits: the request is too old, or the browser left.
        case requestOver
        case shareOver
        case noAnswer
        /// The agent has no place to show one more code.
        case busy

        /// Whether nothing more can come: a link made later must not change what this window said.
        var isFinal: Bool {
            switch self {
            case .letIn, .twoBrowsers, .tooManyWrongCodes, .refused, .shareOver: return true
            case .asking, .waiting, .another, .requestOver, .noAnswer, .busy: return false
            }
        }
    }

    /// - Parameters:
    ///   - codes: What the connection that shows the code said last, and whether it closed.
    ///   - checked: The request the owner checks; nil for the first that comes.
    ///   - letInBefore: When the share had let a browser in as the window opened.
    static func admission(_ codes: (reply: ShareReply?, isOver: Bool), share: SharedWith?, checked: UUID? = nil,
                          letInBefore: Date?) -> Admission {
        if !codes.isOver, case .admission(let code?) = codes.reply {
            return checked == nil || checked == code.waiting.id ? .waiting(code) : .another(code.waiting.id)
        }
        if codes.reply == .busy { return .busy }
        guard let share, !share.isOver else { return codes.reply == nil && !codes.isOver ? .asking : .shareOver }
        if let at = share.admittedAt, at != letInBefore { return .letIn }
        switch share.trouble {
        case .twoBrowsers(let browsers): return .twoBrowsers(browsers)
        case .tooManyWrongCodes: return .tooManyWrongCodes
        case .refused: return .refused
        case nil: break
        }
        if codes.isOver { return .noAnswer }
        return codes.reply == nil ? .asking : .requestOver
    }

    // MARK: - Signing a browser in as the owner

    /// How many requests are shown at once, so that a stranger's later one does not hide the owner's.
    static let signInsShown = 2

    /// One place in the sign-in window. A request that is over leaves its place empty: no other moves under the pointer.
    struct SignInPlace: Equatable {
        let id: UUID
        /// Nil once it is over.
        let shown: ShownSignIn?
    }

    /// What the sign-in window shows.
    enum SignIn: Equatable {
        case asking
        /// `others` ask too, and are not shown.
        case places([SignInPlace], others: Int)
        case signedIn(browser: String)
        case noAnswer
        case busy

        var isFinal: Bool {
            if case .signedIn = self { return true }
            return false
        }
    }

    /// - Parameters:
    ///   - chosen: The requests on screen, each in its place.
    ///   - known: The browsers signed in when the window opened.
    static func signIn(_ codes: (reply: ShareReply?, isOver: Bool), chosen: [UUID], browsers: [SignedInBrowser],
                       known: Set<UUID>) -> SignIn {
        if let browser = browsers.first(where: { !known.contains($0.id) }) { return .signedIn(browser: browser.label) }
        if codes.reply == .busy { return .busy }
        if codes.isOver { return .noAnswer }
        guard case .signIns(let shown) = codes.reply else { return .asking }
        let places = chosen.map { id in SignInPlace(id: id, shown: shown.first { $0.waiting.id == id }) }
        return .places(places, others: shown.count { !chosen.contains($0.waiting.id) })
    }

    /// The requests to show after `chosen`, newest first, in the places that are still free.
    static func filled(_ chosen: [UUID], from shown: [ShownSignIn]) -> [UUID] {
        let others = shown.filter { !chosen.contains($0.waiting.id) }.sorted { $0.waiting.since > $1.waiting.since }
        return chosen + others.prefix(max(0, signInsShown - chosen.count)).map(\.waiting.id)
    }

    /// The requests to show once the owner asks for the others: those still shown, then the ones that waited
    /// when the window was last filled (`seen`), so that asking again and again gains nobody a place.
    static func next(_ chosen: [UUID], from shown: [ShownSignIn], seen: Set<UUID>) -> [UUID] {
        let kept = chosen.filter { id in shown.contains { $0.waiting.id == id } }
        return filled(filled(kept, from: shown.filter { seen.contains($0.waiting.id) }), from: shown)
    }
}
