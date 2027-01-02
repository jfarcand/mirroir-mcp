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
// ABOUTME: The window that shares the iPhone: who and for how long, the link, a link made again, more time, and no relay.
// ABOUTME: No button answers Return, so a key held while the link is made cannot close the one page that shows it.

import HelperLib
import SwiftUI

/// The sharing window's current page.
struct MenuBarShareView: View {
    private static let width: CGFloat = 600

    /// The window's size when it opens on `page`. A link shows in the window that made it, so nothing moves under the pointer.
    static func size(of page: MenuBarSharing.Page) -> CGSize {
        switch page {
        case .form, .link: return CGSize(width: width, height: 520)
        case .newLink, .moreTime: return CGSize(width: width, height: 420)
        case .relayOff, .notReady: return CGSize(width: width, height: 380)
        }
    }

    let size: CGSize

    @ObservedObject var sharing: MenuBarSharing
    /// Whether guests come through the relay, and so use its plan.
    let usesRelay: Bool
    let copy: (String) -> Void
    let turnOnRelay: () -> Void
    let stopAll: () -> Void
    let close: () -> Void

    var body: some View {
        switch sharing.page {
        case .form: MenuBarShareForm(size: size, sharing: sharing, usesRelay: usesRelay, close: close)
        case .link(let link): MenuBarLinkView(size: size, link: link, copy: copy, close: close)
        case .newLink(let share): MenuBarNewLinkView(size: size, sharing: sharing, opened: share, close: close)
        case .moreTime(let share): MenuBarMoreTimeView(size: size, sharing: sharing, share: share, close: close)
        case .relayOff: relayOff(MenuBarSharingModel.watchAgain(sharing.facts))
        case .notReady(let why):
            MenuBarPage(size: size) {
                MenuBarTitle("Sharing is not ready")
                MenuBarNote(why, color: MenuBarStyle.text)
            } footer: {
                Spacer()
                Button(MenuBarText.done, action: close).buttonStyle(MenuBarButton(primary: true))
            }
        case nil:
            MenuBarStyle.ground.frame(width: size.width, height: size.height)
        }
    }

    private func relayOff(_ names: [String]) -> some View {
        MenuBarPage(size: size) {
            MenuBarTitle("Sharing needs the relay")
            Text("It connects your guest's browser to this Mac, and it is off.")
            if !names.isEmpty {
                MenuBarNote("\(SharingText.names(names, most: MenuBarSharingText.mostNames)) can watch again as soon as it is on. To prevent that, stop all sharing first.",
                            color: MenuBarStyle.warning)
            }
            MenuBarNote("The apps you allowed can reach this Mac again too.")
            if let failure = sharing.facts.failure { MenuBarNote(failure, color: MenuBarStyle.warning) }
        } footer: {
            if !names.isEmpty { Button(MenuBarSharingText.stopAll, action: stopAll).buttonStyle(MenuBarButton()) }
            Spacer()
            Button(MenuBarText.notNow, action: close).buttonStyle(MenuBarButton())
            Button("Turn on the relay", action: turnOnRelay).buttonStyle(MenuBarButton(primary: true))
        }
    }
}

/// How long a share lasts: one of a few, or typed.
struct MenuBarDuration: Equatable {
    static let hour = 3_600
    static let day = 24 * 3_600

    /// One of the choices, in seconds; nil for the one typed.
    var choice: Int?
    var typed = ""

    /// Nil while what is typed is not a time.
    var seconds: Int? { choice ?? (try? ShareCommand.typedTime(typed)) }

    /// The first of `choices` that ends after `end`, or one to type.
    static func later(than end: Date, among choices: [Int], at now: Date) -> MenuBarDuration {
        MenuBarDuration(choice: choices.first { now.addingTimeInterval(TimeInterval($0)) > end })
    }

    static func name(_ seconds: Int) -> String {
        seconds % day == 0 ? SharingText.count(seconds / day, "day", "days") : SharingText.count(seconds / hour, "hour", "hours")
    }
}

/// Choices of a duration, and when it would end.
struct MenuBarDurationPicker: View {
    let label: String
    let choices: [Int]
    @Binding var duration: MenuBarDuration
    private static let fieldWidth: CGFloat = 120
    private static let refresh: TimeInterval = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
            MenuBarSegments(label: label, options: choices.map { ($0, MenuBarDuration.name($0)) } + [(nil, "Other…")],
                            selected: duration.choice) { duration.choice = $0 }
            if duration.choice == nil {
                TextField("Such as 2h or 3d", text: $duration.typed).modifier(MenuBarField()).frame(width: Self.fieldWidth + 40)
                    .accessibilityLabel("Another time, such as 2h or 3d")
            }
            TimelineView(.periodic(from: .now, by: Self.refresh)) { context in
                Text(end(at: context.date)).font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
            }
        }
    }

    private func end(at now: Date) -> String {
        let most = "\(SharingText.span(TimingConstants.sharingMaxLifetimeSeconds)) at most."
        guard let seconds = duration.seconds else { return "Type a number and m, h or d, such as 2h or 3d. \(most)" }
        return "Until \(SharingText.Clock(now: now).text(now.addingTimeInterval(TimeInterval(seconds)))). \(most)"
    }
}

private struct MenuBarShareForm: View {
    private static let choices = [8 * MenuBarDuration.hour, MenuBarDuration.day, 7 * MenuBarDuration.day, 30 * MenuBarDuration.day]
    private static let nameWidth: CGFloat = 290

    let size: CGSize
    @ObservedObject var sharing: MenuBarSharing
    let usesRelay: Bool
    let close: () -> Void
    @State private var name = ""
    @State private var duration = MenuBarDuration(choice: TimingConstants.sharingDefaultLifetimeSeconds)
    @FocusState private var editsName: Bool

    private var typed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func make() {
        guard !typed.isEmpty, let seconds = duration.seconds else { return }
        sharing.makeLink(for: typed, lasting: seconds)
    }

    var body: some View {
        MenuBarPage(size: size) {
            MenuBarTitle(MenuBarSharingText.shareWindow)
            MenuBarNote("They watch it live in their browser. They cannot tap or type, and text you copy is not sent.",
                        color: MenuBarStyle.text)
            VStack(alignment: .leading, spacing: 6) {
                Text("Who").font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
                TextField("Their name", text: $name).modifier(MenuBarField()).frame(width: Self.nameWidth)
                    .focused($editsName).accessibilityLabel("Who")
            }
            MenuBarDurationPicker(label: "For how long", choices: Self.choices, duration: $duration)
            MenuBarNote("\(typed.isEmpty ? "They" : typed) will see everything on the screen, messages and one-time codes included.",
                        color: MenuBarStyle.warning)
            MenuBarNote("Before you share, close anything private and consider turning on a Focus. It may not hide everything. "
                + (usesRelay ? "While \(typed.isEmpty ? "their" : typed + "'s") page is open, it uses your plan's time." : ""))
            MenuBarPageFailure(sharing: sharing)
        } footer: {
            Spacer()
            Button(MenuBarText.cancel, action: close).buttonStyle(MenuBarButton())
            Button("Make the link", action: make).buttonStyle(MenuBarButton(primary: true))
                .disabled(typed.isEmpty || duration.seconds == nil || sharing.isAsking)
        }
        .onAppear { editsName = true }
    }
}

/// Why what the page asked was not done.
private struct MenuBarPageFailure: View {
    @ObservedObject var sharing: MenuBarSharing
    var body: some View {
        if let failure = sharing.pageFailure { MenuBarNote(failure, color: MenuBarStyle.warning) }
    }
}

/// A link, the one time it is shown.
struct MenuBarLinkView: View {
    let size: CGSize
    let link: MadeLink
    let copy: (String) -> Void
    let close: () -> Void
    @State private var isCopied = false

    var body: some View {
        MenuBarPage(size: size) {
            MenuBarTitle("Send this link to \(link.name)")
            MenuBarCode(link.url, size: 13)
            MenuBarNote("Send it, then call \(link.name). Ask \(link.name) to open the link and press Continue. "
                + "mirroir then shows you a code to read out.", color: MenuBarStyle.text)
            MenuBarNote("The link alone lets nobody in. It works for one browser, and \(link.name) must use it before "
                + "\(SharingText.Clock(now: Date()).text(link.usableUntil)).")
            if link.replacesBrowser {
                MenuBarNote("Once it is used, the browser \(link.name) uses now is disconnected.", color: MenuBarStyle.warning)
            }
            MenuBarNote("Copy it now: mirroir does not keep it. You can make another one at any time.")
        } footer: {
            if isCopied { MenuBarNote("Copied.") }
            Spacer()
            Button(MenuBarText.done, action: close).buttonStyle(MenuBarButton())
            Button("Copy the link") {
                copy(link.url)
                isCopied = true
            }.buttonStyle(MenuBarButton(primary: true))
        }
    }
}

private struct MenuBarNewLinkView: View {
    let size: CGSize
    @ObservedObject var sharing: MenuBarSharing
    /// As it was when the page opened.
    let opened: SharedWith
    let close: () -> Void

    private var share: SharedWith { sharing.share(opened.id) ?? opened }

    var body: some View {
        MenuBarPage(size: size) {
            MenuBarTitle("Make a new link for \(share.name)?")
            if share.admittedAt == nil {
                Text("A link made before stops working.")
            } else {
                Text("\(share.name) does not need one to come back in the same browser.")
                MenuBarNote("When someone uses the new link and you let them in, the browser \(share.name) uses now is disconnected.",
                            color: MenuBarStyle.warning)
            }
            MenuBarNote("The end stays \(SharingText.Clock(now: Date()).text(share.endsAt)). "
                + "To share with somebody else, choose Share this iPhone.")
            MenuBarPageFailure(sharing: sharing)
        } footer: {
            Spacer()
            Button(MenuBarText.cancel, action: close).buttonStyle(MenuBarButton())
            Button("Make the link") { sharing.makeNewLink(for: share) }.buttonStyle(MenuBarButton(primary: true))
                .disabled(sharing.isAsking)
        }
    }
}

private struct MenuBarMoreTimeView: View {
    private static let choices = [MenuBarDuration.hour, 8 * MenuBarDuration.hour, MenuBarDuration.day, 7 * MenuBarDuration.day]

    let size: CGSize
    @ObservedObject var sharing: MenuBarSharing
    /// As it was when the page opened.
    let opened: SharedWith
    let close: () -> Void
    @State private var duration: MenuBarDuration

    init(size: CGSize, sharing: MenuBarSharing, share: SharedWith, close: @escaping () -> Void) {
        self.size = size
        self.sharing = sharing
        opened = share
        self.close = close
        _duration = State(initialValue: .later(than: share.endsAt, among: Self.choices, at: Date()))
    }

    private var share: SharedWith { sharing.share(opened.id) ?? opened }

    var body: some View {
        MenuBarPage(size: size) {
            MenuBarTitle(MenuBarSharingText.moreTimeWindow(share.name))
            Text("\(share.name)'s share ends \(SharingText.Clock(now: Date()).text(share.endsAt)).")
            MenuBarDurationPicker(label: "Let them watch, from now", choices: Self.choices, duration: $duration)
            if share.admittedAt != nil { MenuBarNote("\(share.name) needs no new link and no new code.") }
            MenuBarPageFailure(sharing: sharing)
        } footer: {
            Spacer()
            Button(MenuBarText.cancel, action: close).buttonStyle(MenuBarButton())
            Button("Give more time") {
                if let seconds = duration.seconds { sharing.giveTime(seconds, to: share) }
            }
            .buttonStyle(MenuBarButton(primary: true)).disabled(duration.seconds == nil || sharing.isAsking)
        }
    }
}
