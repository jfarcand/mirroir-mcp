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
// ABOUTME: mirroir.app's sharing: who is there, the codes of the window that shows one, and every change the owner makes.
// ABOUTME: Whatever asks the agent runs off the main thread; a code works only while its window is open.

import Foundation
import HelperLib

/// Lifecycle: `start()` once at launch, `stop()` at quit. It goes on with the relay off, so that an end always works.
@MainActor
final class MenuBarSharing: ObservableObject {

    typealias Model = MenuBarSharingModel

    /// What the window that shares shows.
    enum Page: Equatable {
        case form
        /// Nobody can reach this Mac.
        case relayOff
        case notReady(String)
        /// A question first: a new link replaces the one before it.
        case newLink(SharedWith)
        case moreTime(SharedWith)
        case link(MadeLink)
    }

    /// The window that lets one guest in.
    struct LetIn: Equatable {
        let id: ShareID
        let name: String
        /// When the share had let a browser in as the window opened.
        let before: Date?
        /// The request the owner checks: the first that came, or the one they asked to check since.
        var request: UUID?
        var share: SharedWith?
        var state = Model.Admission.asking
    }

    /// The window that signs a browser in as the owner.
    struct SignIn: Equatable {
        /// The browsers signed in when it opened.
        let known: Set<UUID>
        /// The requests on screen, each in its place.
        var chosen: [UUID] = []
        /// The requests there were when the places were filled.
        var seen: Set<UUID> = []
        var state = Model.SignIn.asking
    }

    /// What one share's log says.
    struct Activity: Equatable {
        let id: ShareID
        let events: [ShareEvent]
        let connectedSince: Date?
    }

    @Published private(set) var facts = MenuBarSharingFacts()
    @Published private(set) var page: Page?
    /// Why what the page asked was not done.
    @Published private(set) var pageFailure: String?
    /// Whether the agent is being asked to do what the page says.
    @Published private(set) var isAsking = false
    @Published private(set) var letIn: LetIn?
    @Published private(set) var signIn: SignIn?
    /// Why what the window with a code asked was not done.
    @Published private(set) var codeFailure: String?
    @Published private(set) var activity: Activity?

    /// Called when `facts` changed.
    var onChange: ((MenuBarSharingFacts) -> Void)?
    /// Called with what started to wait for the owner.
    var onNewRequest: ((Model.Title) -> Void)?
    /// Called when the page on screen has done what it asked, and has nothing more to show.
    var onPageDone: (() -> Void)?

    private let directory: String
    private let retryDelay: TimeInterval
    private lazy var client = SharingClient(directory: directory, retryDelay: retryDelay) { [weak self] in
        Task { @MainActor in self?.readList() }
    }
    /// The `admit` or `signIns` of the window on screen.
    private var codes: SharingFeed?
    /// The requests already told of.
    private var seen: Set<UUID> = []
    /// The share whose activity is on screen.
    private var followed: ShareID?
    private var activityReads: Task<Void, Never>?
    /// Seconds between two reads of it: a visit is written down some time after it ended, which changes no list.
    private static let activityInterval: TimeInterval = 15
    /// Tells an answer to the page on screen from a late one to a page that was closed.
    private var pageNumber = 0

    init(directory: String, retryDelay: TimeInterval) {
        self.directory = directory
        self.retryDelay = retryDelay
    }

    func start() { client.watch.start() }

    /// Stop for good: the codes on screen stop working.
    func stop() {
        client.watch.stop()
        closeCodes()
        followActivity(of: nil)
    }

    func share(_ id: ShareID) -> SharedWith? { facts.shares.first { $0.id == id } }

    // MARK: - What the agent says

    private func readList() {
        var next = facts
        switch client.watch.current.reply {
        case .view(let view):
            next.problem = nil
            // Each list says when it was read: one that says nothing else would draw everything again.
            if view.differs(from: facts.view) || view.page != facts.view?.page { next.view = view }
        case .refused(let why): (next.view, next.problem) = (nil, .unreadable(why))
        case .busy: (next.view, next.problem) = (nil, .busy)
        default: break
        }
        store(next)
        if let view = next.view { tellOfNewRequests(in: view) }
        readCodes()
        if let followed { readActivity(of: followed) }
    }

    private func store(_ next: MenuBarSharingFacts) {
        guard next != facts else { return }
        facts = next
        onChange?(next)
    }

    private func tellOfNewRequests(in view: SharingView) {
        let guests = view.list.shares.compactMap { share in share.waiting.map { (id: $0.id, share: share) } }
        let new = guests.filter { !seen.contains($0.id) && !showsRequest(of: $0.share.id) }
        let signIns = view.signIns.filter { !seen.contains($0.id) }
        let waiting = Set(guests.map(\.id)).union(view.signIns.map(\.id))
        // Without the agent nothing waits: what it told of before is not told again when it is back.
        seen = view.page == nil ? seen : waiting
        for one in new { onNewRequest?(.guest(MenuBarSharingText.openedTitle(one.share.name))) }
        if !signIns.isEmpty, signIn?.state.isFinal ?? true { onNewRequest?(.signIn(MenuBarSharingText.signInTitle(signIns.count))) }
    }

    /// Whether the window on screen shows a request for the share `id` as it comes.
    private func showsRequest(of id: ShareID) -> Bool { letIn.map { $0.id == id && !$0.state.isFinal } ?? false }

    /// Move the window that shows a code on to what happened.
    private func readCodes() {
        let current: (reply: ShareReply?, isOver: Bool) = codes?.current ?? (nil, true)
        if var next = letIn, !next.state.isFinal {
            // While there is no list, the connection that shows the code still says whether it works.
            let share = facts.view == nil ? next.share : share(next.id)
            if next.request == nil, case .admission(let code?) = current.reply { next.request = code.waiting.id }
            next.state = Model.admission(current, share: share, checked: next.request, letInBefore: next.before)
            next.share = share ?? next.share
            if next != letIn { letIn = next }
            if next.state.isFinal { stopCodes() }
        }
        if var next = signIn, !next.state.isFinal {
            if case .signIns(let shown) = current.reply {
                if next.chosen.isEmpty { next.seen = Set(shown.map(\.waiting.id)) }
                next.chosen = Model.filled(next.chosen, from: shown)
            }
            next.state = Model.signIn(current, chosen: next.chosen, browsers: facts.view?.browsers ?? [], known: next.known)
            if next != signIn { signIn = next }
            if next.state.isFinal { stopCodes() }
        }
    }

    // MARK: - The windows

    /// Open `page`, or none.
    func show(_ page: Page?) {
        pageNumber += 1
        (pageFailure, isAsking) = (nil, false)
        self.page = page
    }

    /// Show the mark and the code of whoever waits for the share `id`. Whatever code was shown before stops working.
    func openLetIn(_ id: ShareID) {
        closeCodes()
        guard let share = share(id) else { return }
        letIn = LetIn(id: id, name: share.name, before: share.admittedAt, share: share)
        showCodes(.admit(id))
        setLettingIn(true)
    }

    /// Check the request that came in place of the first: its mark and its code show.
    func checkAnother(_ request: UUID) {
        letIn?.request = request
        readCodes()
    }

    /// Show the codes of the browsers that asked last to sign in as the owner.
    func openSignIn() {
        closeCodes()
        guard let view = facts.view else { return }
        signIn = SignIn(known: Set(view.browsers.map(\.id)))
        showCodes(.signIns)
    }

    /// Show the browsers that ask and are not on screen, in the places of those that are over.
    func showOtherSignIns() {
        guard var next = signIn, case .signIns(let shown) = codes?.current.reply else { return }
        next.chosen = Model.next(next.chosen, from: shown, seen: next.seen)
        next.seen = Set(shown.map(\.waiting.id))
        signIn = next
        readCodes()
    }

    /// The window was closed: its code stops working.
    func closeCodes() {
        stopCodes()
        (letIn, signIn, codeFailure) = (nil, nil, nil)
        setLettingIn(false)
    }

    private func stopCodes() {
        codes?.stop()
        codes = nil
    }

    private func showCodes(_ request: ShareRequest) {
        codes = client.codes(request) { [weak self] in
            Task { @MainActor in self?.readCodes() }
        }
    }

    private func setLettingIn(_ isOpen: Bool) {
        var next = facts
        next.isLettingIn = isOpen
        store(next)
    }

    /// Follow what happened with the share `id`; nil to stop.
    func followActivity(of id: ShareID?) {
        if id != activity?.id { activity = nil }
        followed = id
        activityReads?.cancel()
        activityReads = id.map { id in
            Task { [weak self] in
                while !Task.isCancelled {
                    self?.readActivity(of: id)
                    try? await Task.sleep(nanoseconds: UInt64(Self.activityInterval * 1_000_000_000))
                }
            }
        }
    }

    private func readActivity(of id: ShareID) {
        Task {
            guard case .done(.events(let events, let since)) = await ask(.events(id)), followed == id else { return }
            let next = Activity(id: id, events: events, connectedSince: since)
            if next != activity { activity = next }
        }
    }

    // MARK: - Changes

    private enum Answer: Sendable {
        case done(ShareReply)
        case not(String)
    }

    /// What the agent, or the files without it, answer. Without the agent the list is read again before this returns; with it, the
    /// new one comes soon after.
    private func ask(_ request: ShareRequest) async -> Answer {
        let client = client
        return await Task.detached {
            do {
                let reply = try client.perform(request)
                if request.changesTheList { _ = client.latest() }
                switch reply {
                case .refused(let why): return .not(why)
                case .busy: return .not(SharingText.busy)
                case .gone: return .not(MenuBarSharingText.alreadyOver)
                default: return .done(reply)
                }
            } catch {
                return .not(error.localizedDescription)
            }
        }.value
    }

    /// Share the iPhone with `name`, for `seconds` from now.
    func makeLink(for name: String, lasting seconds: Int) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        askForPage(.share(name: name, seconds: seconds)) { [weak self] reply in
            self?.link(reply, replaces: false)
        }
    }

    func makeNewLink(for share: SharedWith) {
        askForPage(.newLink(share.id)) { [weak self] reply in
            // As it is now: the guest may have been let in since the page opened.
            self?.link(reply, replaces: (self?.share(share.id) ?? share).admittedAt != nil)
        }
    }

    /// Let the guest watch for `seconds` from now. The page closes once it is done.
    func giveTime(_ seconds: Int, to share: SharedWith) {
        askForPage(.moreTime(share.id, seconds: seconds)) { _ in nil }
    }

    private func link(_ reply: ShareReply, replaces: Bool) -> Page? {
        guard case .link(let name, let url, let end) = reply else { return nil }
        return .link(MadeLink(name: name, url: url, endsAt: end, usableUntil: ShareRules.linkEnd(from: Date(), shareEnd: end), replacesBrowser: replaces))
    }

    /// Do what the page on screen asks, then show the page `next` gives. A page closed meanwhile stays closed.
    private func askForPage(_ request: ShareRequest, next: @escaping @MainActor (ShareReply) -> Page?) {
        guard !isAsking else { return }
        (pageFailure, isAsking) = (nil, true)
        let mine = pageNumber
        Task {
            let answer = await ask(request)
            // A new link can leave the list as it was.
            if let followed { readActivity(of: followed) }
            guard mine == pageNumber else { return }
            isAsking = false
            switch answer {
            case .not(let why): pageFailure = why
            case .done(let reply):
                show(next(reply))
                if page == nil { onPageDone?() }
            }
        }
    }

    /// End the share `id`, or every share when nil.
    func end(_ id: ShareID?) {
        let name = id.flatMap(share)?.name
        change(id.map(ShareRequest.end) ?? .endAll) { facts, reply in
            guard case .ended(let result) = reply else { return }
            if result.outcome == .everyoneEnded, id != nil {
                facts.said = .everyoneEnded(asked: name, wasUnreadable: result.wasUnreadable)
            } else if result.isStillClosing {
                facts.said = .stillClosing(name: name)
            }
        }
    }

    /// Refuse the guest's request `id`, which cancels the link.
    func refuse(_ id: UUID) { askForCodes(.refuse(id)) }
    func refuseSignIn(_ id: UUID) { askForCodes(.refuseSignIn(id)) }
    func signOut(_ id: UUID) { change(.signOut(id)) }

    /// Do what the window with a code asks. Why it was not done shows there, and goes with it.
    private func askForCodes(_ request: ShareRequest) {
        codeFailure = nil
        let mine = codes
        Task {
            guard case .not(let why) = await ask(request), mine === codes, mine != nil else { return }
            codeFailure = why
        }
    }

    /// The notices of what was done, or not done, were read.
    func dismiss() {
        var next = facts
        (next.said, next.failure) = (nil, nil)
        store(next)
    }

    private func change(_ request: ShareRequest,
                        then record: @escaping @MainActor (inout MenuBarSharingFacts, ShareReply) -> Void = { _, _ in }) {
        var before = facts
        before.failure = nil
        store(before)
        Task {
            let answer = await ask(request)
            var next = facts
            switch answer {
            case .not(let why): next.failure = why
            case .done(let reply): record(&next, reply)
            }
            store(next)
        }
    }
}

private extension ShareRequest {
    /// Without the agent the list is read again only now and then, so what changes it reads it at once.
    var changesTheList: Bool {
        switch self {
        case .share, .newLink, .moreTime, .end, .endAll, .refuse, .refuseSignIn, .signOut, .signOutAll: return true
        case .watch, .admit, .signIns, .list, .events: return false
        }
    }
}
