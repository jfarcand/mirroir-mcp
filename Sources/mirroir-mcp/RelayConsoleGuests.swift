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
// ABOUTME: What the guests screens of the terminal app do: which one is open, who is selected, and what each key asks serve.
// ABOUTME: A key acts on the share or the request on screen by its id, so a list that changes under it ends nobody else.

import Foundation
import HelperLib

/// Used by the loop's thread alone, but for `stop`.
final class RelayConsoleGuests: @unchecked Sendable {
    // @unchecked Sendable: `state` belongs to the loop's thread; the feeds guard themselves.

    typealias Snapshot = RelayConsoleSnapshot
    typealias Screen = RelayConsoleGuestsScreen

    enum Page: Equatable {
        case list
        case person(ShareID)
        /// `before` is when the share last let a browser in, so that the next one is told apart.
        case admit(ShareID, before: Date?)
        /// `known` are the browsers signed in when it opened.
        case signIns(known: Set<UUID>)
        case form(ShareForm)
        case moreTime(ShareID, TypedText)
        case stopAll
        case link(MadeLink)
    }

    private struct State {
        var page = Page.list
        var selected: ShareID?
        /// Whether somebody is selected without being asked for, as when the list opens.
        var selectsFirst = true
        var notice: Snapshot.GuestLine?
        /// The `admit` or `signIns` of the page on screen.
        var codes: RelayConsoleShareFeed?
        /// The requests whose codes were drawn last: the ones `x` refuses.
        var drawnRequests: [UUID] = []
        /// When the page opened, in seconds since the Mac started.
        var openedAt: TimeInterval = 0
    }

    private let directory: String
    private let now: @Sendable () -> Date
    private let linkHold: TimeInterval
    private let watch: RelayConsoleShareFeed
    private var state = State()

    /// - Parameter linkHold: How long a link stays on screen whatever was typed ahead.
    init(directory: String, retryDelay: TimeInterval, linkHold: TimeInterval = TimingConstants.sharingLinkHoldSeconds,
         now: @escaping @Sendable () -> Date) {
        self.directory = directory
        self.linkHold = linkHold
        self.now = now
        watch = RelayConsoleShareFeed(directory: directory, request: .watch, retryDelay: retryDelay)
    }

    /// Follow who is there. A second call does nothing.
    func start() { watch.start() }

    /// Stop for good: the codes on screen stop working.
    func stop() {
        watch.stop()
        state.codes?.stop()
    }

    /// Show the list, as when `g` is pressed on the panel.
    func open() {
        go(to: .list)
        state.selected = nil
        state.selectsFirst = true
        state.notice = nil
    }

    private var view: SharingView? {
        guard case .view(let view) = watch.current.reply else { return nil }
        return view
    }

    private var clock: SharingText.Clock { SharingText.Clock(now: now()) }

    private func share(_ id: ShareID) -> SharedWith? { view?.list.shares.first { $0.id == id } }

    // MARK: - What is drawn

    /// The panel's row about guests; nil when there is nothing to say.
    func panelRow() -> Snapshot.Row? {
        if case .refused = watch.current.reply { return Screen.unreadable }
        return view.flatMap(Screen.panelRow)
    }

    /// The screen that is open, moved on first when what it waited for has happened.
    func snapshot() -> Snapshot.Guests {
        settle()
        var drawn = lines()
        // At the top, under the title, where a long list or a small window cannot push it out of sight.
        if let notice = state.notice {
            // What just happened is said alone: two notices do not fit a small window.
            drawn.lines.removeAll { $0 == Screen.withoutServe }
            drawn.lines.insert(contentsOf: [notice, .blank], at: drawn.lines.first?.kind == .heading ? 1 : 0)
        }
        return drawn
    }

    private func lines() -> Snapshot.Guests {
        state.drawnRequests = []
        // These two need no list, and a link is shown only once.
        if case .form(let form) = state.page { return Screen.form(form, clock) }
        if case .link(let link) = state.page { return Screen.link(link, clock) }
        guard let view else { return Screen.noList(watch.current.reply) }
        switch state.page {
        case .list, .form, .link: return Screen.list(view, selected: state.selected, clock)
        case .stopAll: return Screen.stopAll(view.list)
        case .signIns:
            // The newest first: the owner has just asked, and others cannot push theirs out of sight.
            let waiting = signIns
            let shown = Array(waiting.reversed().prefix(Screen.signInsShown))
            state.drawnRequests = shown.map(\.waiting.id)
            return Screen.signIns(shown, more: waiting.count - shown.count, isOver: state.codes?.current.isOver ?? true)
        case .person(let id): return share(id).map { Screen.person($0, clock) } ?? Screen.list(view, selected: nil, clock)
        case .moreTime(let id, let typed):
            return share(id).map { Screen.moreTime($0.name, typed, clock) } ?? Screen.list(view, selected: nil, clock)
        case .admit(let id, _):
            let code = code
            state.drawnRequests = code.map { [$0.waiting.id] } ?? []
            return share(id).map { Screen.admit($0, code, isOver: state.codes?.current.isOver ?? true, clock) }
                ?? Screen.list(view, selected: nil, clock)
        }
    }

    /// The mark and the code on screen.
    private var code: ShownGuestCode? {
        guard let codes = state.codes?.current, !codes.isOver, case .admission(let code) = codes.reply else { return nil }
        return code
    }

    private var signIns: [ShownSignIn] {
        guard let codes = state.codes?.current, !codes.isOver, case .signIns(let shown) = codes.reply else { return [] }
        return shown
    }

    /// Leave a page whose share is over or whose guest is in, and a selection that is gone.
    ///
    /// It goes to the list with nobody selected: a key meant for the page that closed acts on nobody.
    private func settle() {
        guard let view else { return }
        if let selected = state.selected, share(selected) == nil { state.selected = nil }
        if state.selectsFirst, let first = view.list.shares.first(where: { $0.waiting != nil }) ?? view.list.shares.first {
            state.selected = first.id
            state.selectsFirst = false
        }
        switch state.page {
        case .person(let id), .moreTime(let id, _), .admit(let id, _):
            guard let share = share(id), !share.isOver || state.page == .person(id) else {
                return leave(.notice(.info, "That share has ended."))
            }
            if case .admit(_, let before) = state.page, code == nil, let at = share.admittedAt, at != before {
                leave(.notice(.ok, Screen.isIn(share)))
            }
        case .signIns(let known):
            guard let browser = view.browsers.first(where: { !known.contains($0.id) }) else { return }
            leave(.notice(.ok, "Signed in as you: \(Screen.printable(browser.label))."))
        case .list, .form, .stopAll, .link: break
        }
    }

    private func leave(_ notice: Snapshot.GuestLine) {
        go(to: .list)
        state.selected = nil
        state.notice = notice
    }

    // MARK: - Keys

    /// Carry out a key.
    ///
    /// - Returns: false when it leaves the guests screens.
    func press(_ key: RelayConsoleKey) -> Bool {
        if key != .up, key != .down { state.notice = nil }
        switch state.page {
        case .form, .link: break
        case .list where view == nil: return key != .escape
        // Nobody is on screen, so nothing can be done to them.
        case _ where view == nil:
            if key == .escape { go(to: .list) }
            return true
        default: break
        }
        switch state.page {
        case .list: return pressOnList(key)
        case .person(let id): pressOnPerson(key, id)
        case .admit(let id, _): pressOnAdmit(key, id)
        case .signIns: pressOnSignIns(key)
        case .form(let form): pressOnForm(key, form)
        case .moreTime(let id, let typed): pressOnMoreTime(key, id, typed)
        case .stopAll:
            if key == .character("y") { end(nil) } else if key == .escape || key == .character("n") { go(to: .list) }
        case .link(let link):
            // It is shown once: a key typed while it was being made does not close it.
            guard ProcessInfo.processInfo.systemUptime - state.openedAt >= linkHold else { break }
            if key == .enter, let share = link.share { admit(share) } else if key == .escape { go(to: .list) }
        }
        return true
    }

    private func pressOnList(_ key: RelayConsoleKey) -> Bool {
        switch key {
        case .escape: return false
        case .up, .character("k"): move(-1)
        case .down, .character("j"): move(1)
        case .character("n"): go(to: .form(ShareForm()))
        case .character("s"):
            if let list = view?.list, !list.shares.isEmpty || list.isUnreadable { go(to: .stopAll) }
        case .character("b"): signInABrowser()
        case .enter:
            guard let share = state.selected.flatMap(share) else { break }
            if share.waiting == nil { go(to: .person(share.id)) } else { admit(share.id) }
        case .character("x"):
            if let id = state.selected { end(id) }
        default: break
        }
        return true
    }

    private func pressOnPerson(_ key: RelayConsoleKey, _ id: ShareID) {
        switch key {
        case .escape: go(to: .list)
        case .character("x"): end(id)
        case .character("e"): if share(id)?.isOver == false { go(to: .moreTime(id, TypedText(Screen.defaultTime))) }
        case .character("l"): newLink(id)
        case .enter: if share(id)?.waiting != nil { admit(id) }
        default: break
        }
    }

    private func pressOnAdmit(_ key: RelayConsoleKey, _ id: ShareID) {
        switch key {
        case .escape: go(to: .list)
        case .character("l"): newLink(id)
        case .character("x"):
            // Only the request drawn. With none there, x does nothing: it never ends a share from here.
            for id in state.drawnRequests { _ = ask(.refuse(id)) }
        default: break
        }
    }

    private func pressOnSignIns(_ key: RelayConsoleKey) {
        switch key {
        case .escape: go(to: .list)
        case .character("x"): for id in state.drawnRequests { _ = ask(.refuseSignIn(id)) }
        default: break
        }
    }

    private func pressOnForm(_ key: RelayConsoleKey, _ form: ShareForm) {
        var form = form
        switch key {
        case .escape: go(to: .list)
        case .up, .down:
            form.isOnTime.toggle()
            state.page = .form(form)
        case .enter:
            guard let name = checked({ try ShareRules.validName(form.name.text) }),
                  let seconds = checked({ try Screen.seconds(form.time.text) }) else { return }
            makeLink(.share(name: name, seconds: seconds), replaces: false) { $0.name == name }
        case .backspace, .character:
            if form.isOnTime { form.time.press(key) } else { form.name.press(key) }
            state.page = .form(form)
        }
    }

    private func pressOnMoreTime(_ key: RelayConsoleKey, _ id: ShareID, _ typed: TypedText) {
        var typed = typed
        switch key {
        case .escape: go(to: .person(id))
        case .enter:
            guard let seconds = checked({ try Screen.seconds(typed.text) }),
                  case .moreTime(let name, let end) = ask(.moreTime(id, seconds: seconds)) else { return }
            _ = latest()
            go(to: .person(id))
            state.notice = .notice(.ok, "\(name) can watch until \(clock.text(end)). They need no new link and no new code.")
        case .up, .down: break
        case .backspace, .character:
            typed.press(key)
            state.page = .moreTime(id, typed)
        }
    }

    // MARK: - Steps

    /// Open `page`. The codes of the page before it stop working.
    private func go(to page: Page) {
        state.codes?.stop()
        state.codes = nil
        state.drawnRequests = []
        state.openedAt = ProcessInfo.processInfo.systemUptime
        state.page = page
    }

    private func move(_ step: Int) {
        guard let shares = view?.list.shares, !shares.isEmpty else { return }
        let place = state.selected.flatMap { id in shares.firstIndex { $0.id == id } }
        state.selected = shares[place.map { min(max($0 + step, 0), shares.count - 1) } ?? 0].id
    }

    private func admit(_ id: ShareID) {
        go(to: .admit(id, before: share(id)?.admittedAt))
        showCodes(.admit(id))
    }

    private func signInABrowser() {
        guard let view, !view.signIns.isEmpty else { return }
        go(to: .signIns(known: Set(view.browsers.map(\.id))))
        showCodes(.signIns)
    }

    private func showCodes(_ request: ShareRequest) {
        let feed = RelayConsoleShareFeed(directory: directory, request: request)
        state.codes = feed
        feed.start()
    }

    private func newLink(_ id: ShareID) {
        guard let share = share(id), !share.isOver else { return }
        makeLink(.newLink(id), replaces: share.admittedAt != nil) { $0.id == id }
    }

    private func makeLink(_ request: ShareRequest, replaces: Bool, to isTheirs: (SharedWith) -> Bool) {
        guard case .link(let name, let url, let end) = ask(request) else { return }
        // The list names the share the link belongs to. Without it the link is shown all the same.
        let share = latest()?.list.shares.first { isTheirs($0) && !$0.isOver }?.id
        go(to: .link(MadeLink(share: share, name: name, url: url, endsAt: end,
                              usableUntil: ShareRules.linkEnd(from: now(), shareEnd: end), replacesBrowser: replaces)))
    }

    /// End the share `id`, or every share when nil. Nobody is selected after it, so that a second press ends nobody else.
    private func end(_ id: ShareID?) {
        let name = id.flatMap(share)?.name
        guard case .ended(let result) = ask(id.map(ShareRequest.end) ?? .endAll) else { return }
        _ = latest()
        go(to: .list)
        let isSaved = result.outcome != .notSaved
        if isSaved { state.selected = nil }
        // Only serve answers so, and its list says which end is not saved and what to do.
        guard isSaved else { return }
        state.notice = .notice(result.outcome == .everyoneEnded ? .fail : .ok, SharingText.ended(result, asked: name))
    }

    /// The list as it is after a change made here, which the watch uses until it learns more.
    private func latest() -> SharingView? {
        guard case .view(let view) = try? ShareOwnerControl(directory: directory).perform(.list) else { return nil }
        watch.take(view)
        return view
    }

    /// What serve, or the files without it, answer to `request`. What was not done is said on the screen, and is nil here.
    private func ask(_ request: ShareRequest) -> ShareReply? {
        let reply = checked { try ShareOwnerControl(directory: directory).perform(request) }
        switch reply {
        case .refused(let why): state.notice = .notice(.fail, why)
        case .gone: state.notice = .notice(.info, "That is already over.")
        case .busy: state.notice = .notice(.fail, Screen.busy)
        default: return reply
        }
        return nil
    }

    private func checked<Value>(_ work: () throws -> Value) -> Value? {
        do {
            return try work()
        } catch {
            state.notice = .notice(.fail, error.localizedDescription)
            return nil
        }
    }
}
