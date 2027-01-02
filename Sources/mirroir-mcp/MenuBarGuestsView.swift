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
// ABOUTME: The Sharing window: everyone the iPhone is or was shared with, one of them on the right, and the owner's browsers.
// ABOUTME: What is selected stays selected by its id until the owner clicks another, so End never moves to another person.

import HelperLib
import SwiftUI

struct MenuBarGuestsView: View {
    static let size = CGSize(width: 780, height: 720)
    private static let sidebarWidth: CGFloat = 206
    /// Seconds between two draws of the times.
    private static let refresh: TimeInterval = 30

    enum Selected: Hashable {
        case share(ShareID)
        case browsers
    }

    @ObservedObject var sharing: MenuBarSharing
    @State var selected: Selected?
    let perform: (MenuBarSharingAction) -> Void

    private var list: SharingList? { sharing.facts.view?.list }

    /// What the window opens on when nobody is named: who waits, then the first.
    static func first(in facts: MenuBarSharingFacts) -> Selected? {
        (facts.shares.first { $0.waiting != nil } ?? facts.shares.first).map { .share($0.id) }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: Self.refresh)) { context in
            let clock = SharingText.Clock(now: context.date)
            HStack(spacing: 0) {
                sidebar(clock)
                Rectangle().fill(MenuBarStyle.line).frame(width: 1)
                page(clock)
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(MenuBarStyle.text)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(MenuBarStyle.ground)
        .environment(\.colorScheme, .dark)
        .onAppear(perform: follow)
        .onChange(of: selected, follow)
    }

    private func follow() {
        if case .share(let id) = selected { sharing.followActivity(of: id) } else { sharing.followActivity(of: nil) }
    }

    // MARK: - The list

    private func sidebar(_ clock: SharingText.Clock) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(list?.shares ?? [], id: \.id) { row($0.name, SharingText.state($0), .share($0.id)) }
                Button(MenuBarSharingText.share) { perform(.share) }
                    .buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(MenuBarStyle.brand)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                if let ended = list?.ended, !ended.isEmpty {
                    title("Ended")
                    ForEach(ended, id: \.id) { row($0.name, MenuBarSharingText.begins(clock.text($0.ending.at)), .share($0.id)) }
                }
                title("You")
                row("Your browsers", sharing.facts.view.map { "\($0.browsers.count) signed in" } ?? "Not known now", .browsers)
            }
            .padding(.vertical, 20).padding(.horizontal, 10)
        }
        .frame(width: Self.sidebarWidth).frame(maxHeight: .infinity)
        .background(MenuBarStyle.field)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
            .padding(EdgeInsets(top: 14, leading: 12, bottom: 4, trailing: 12))
    }

    private func row(_ name: String, _ detail: String, _ value: Selected) -> some View {
        Button { selected = value } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                Text(detail).font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(selected == value ? MenuBarStyle.line : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected == value ? .isSelected : [])
    }

    // MARK: - The page

    private func page(_ clock: SharingText.Clock) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { content(clock) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(EdgeInsets(top: 24, leading: 28, bottom: 20, trailing: 28))
            }
            .id(selected)
            if let failure = sharing.facts.failure {
                MenuBarNote(failure, color: MenuBarStyle.warning).padding(.horizontal, 28).padding(.bottom, 12)
            }
            if case .share(let id) = selected, let share = sharing.share(id) { buttons(share) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func content(_ clock: SharingText.Clock) -> some View {
        if case .browsers = selected {
            MenuBarBrowsersView(sharing: sharing, clock: clock)
        } else if list?.isUnreadable == true {
            MenuBarTitle(MenuBarSharingText.unreadableTitle)
            MenuBarNote(MenuBarSharingText.unreadableText, color: MenuBarStyle.warning)
            Button(MenuBarSharingText.stopAll) { perform(.stopAll) }.buttonStyle(MenuBarButton())
        } else if case .share(let id) = selected, let share = sharing.share(id) {
            MenuBarTitle(share.name)
            MenuBarPairs(facts(share, clock))
            if share.waiting != nil {
                Button(MenuBarSharingText.checkAndLetIn) { perform(.letIn(share.id)) }.buttonStyle(MenuBarButton(primary: true))
            }
            ForEach(SharingText.warnings(share, clock), id: \.self) {
                MenuBarNote(MenuBarSharingText.begins($0) + ".", color: MenuBarStyle.warning)
            }
            activity(share.name, clock)
        } else if case .share(let id) = selected, let ended = list?.ended.first(where: { $0.id == id }) {
            MenuBarTitle(ended.name)
            MenuBarPairs([("Ended", (ended.ending.isAbout ? "About " : "") + MenuBarSharingText.begins(clock.text(ended.ending.at))),
                          ("How", MenuBarSharingText.how(ended.ending))] + figures(ended.figures, seconds: ended.figures.seconds))
            activity(ended.name, clock)
        } else {
            MenuBarTitle(MenuBarSharingText.manageWindow)
            MenuBarNote(nobody)
        }
    }

    private var nobody: String {
        if let problem = sharing.facts.problem { return problem.text }
        guard let list else { return "Asking mirroir who the iPhone is shared with." }
        return list.shares.isEmpty ? "The iPhone is shared with nobody." : "Choose a person on the left."
    }

    private func facts(_ share: SharedWith, _ clock: SharingText.Clock) -> [(String, String)] {
        [("Now", MenuBarSharingText.now(share, clock)), ("Until", MenuBarSharingText.begins(clock.text(share.endsAt)))]
            + [("Browser", share.browser.map(MenuBarSharingText.asReported) ?? "Nobody was let in yet")]
            + figures(share.figures, seconds: share.isWatching ? share.figures.seconds(at: clock.now) : share.figures.seconds) + [("May", "Watch. Not tap or type.")]
    }

    private func figures(_ figures: ShareFigures, seconds: Int) -> [(String, String)] {
        var rows: [(String, String)] = []
        if figures.visits > 0 {
            rows.append(("Page open for", "\(SharingText.span(seconds)), in \(SharingText.count(figures.visits, "visit", "visits"))"))
        }
        if let address = figures.address { rows.append(("Address", MenuBarSharingText.asReported(address))) }
        if figures.refused > 0 { rows.append(("Refused", SharingText.refusals(figures))) }
        return rows
    }

    @ViewBuilder
    private func activity(_ name: String, _ clock: SharingText.Clock) -> some View {
        if let activity = sharing.activity, selected == .share(activity.id) {
            let lines = MenuBarSharingText.events(activity.events, connectedSince: activity.connectedSince, clock)
            VStack(alignment: .leading, spacing: 6) {
                MenuBarHeading("What happened")
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text(line.when).foregroundStyle(MenuBarStyle.muted).frame(width: 130, alignment: .leading)
                            Text(line.what).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            MenuBarNote("Each line is kept on this Mac for \(SharingText.count(max(1, EnvConfig.activityLogRetentionDays), "day", "days")). "
                + "What \(name) saw is never recorded.")
        }
    }

    private func buttons(_ share: SharedWith) -> some View {
        HStack(spacing: 12) {
            if !share.isOver {
                Button(MenuBarSharingText.moreTime) { perform(.moreTime(share.id)) }.buttonStyle(MenuBarButton())
                Button(MenuBarSharingText.newLink) { perform(.newLink(share.id)) }.buttonStyle(MenuBarButton())
            }
            Spacer(minLength: 0)
            Button(share.isOver ? MenuBarSharingText.endAgain : MenuBarSharingText.end(share.name)) { perform(.end(share.id)) }
                .buttonStyle(MenuBarButton())
        }
        .lineLimit(1)
        .padding(EdgeInsets(top: 14, leading: 28, bottom: 20, trailing: 28))
    }
}

/// The browsers signed in as the owner. One signed out keeps its place while the page is open, so that a
/// second click never signs out the next one.
private struct MenuBarBrowsersView: View {
    @ObservedObject var sharing: MenuBarSharing
    let clock: SharingText.Clock
    @State private var shown: [SignedInBrowser] = []

    private var browsers: [SignedInBrowser] { sharing.facts.view?.browsers ?? [] }

    /// `shown` as they are now, then those that came since.
    static func placed(_ shown: [SignedInBrowser], _ browsers: [SignedInBrowser]) -> [SignedInBrowser] {
        shown.map { one in browsers.first { $0.id == one.id } ?? one }
            + browsers.filter { one in !shown.contains { $0.id == one.id } }.sorted { $0.signedInAt < $1.signedInAt }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            MenuBarTitle("Your browsers")
            MenuBarNote("They can open your sharing page from anywhere, see who watches and end it. They cannot share the iPhone.",
                        color: MenuBarStyle.text)
            if sharing.facts.view == nil {
                MenuBarNote(sharing.facts.problem?.text ?? "Asking mirroir which browsers are signed in.", color: MenuBarStyle.warning)
            }
            VStack(spacing: 0) { ForEach(Self.placed(shown, browsers), id: \.id, content: row) }
            if let page = sharing.facts.view?.page {
                Text("To sign one in, open this page there and press Sign in. Its code shows here.")
                MenuBarCode(page, size: 13)
            }
            MenuBarNote("A browser is signed out after \(SharingText.span(TimingConstants.sharingSignInUnusedSeconds)) without use, "
                + "or \(SharingText.span(TimingConstants.sharingSignInMaxSeconds)) in all.")
        }
        .onAppear { shown = Self.placed(shown, browsers) }
        .onChange(of: browsers) { shown = Self.placed(shown, browsers) }
    }

    private func row(_ browser: SignedInBrowser) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(MenuBarStyle.line).frame(height: 1)
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(MenuBarSharingText.printable(browser.label))
                    Text("As reported. Signed in \(clock.day(browser.signedInAt)), last used \(clock.text(browser.lastUsedAt))")
                        .font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
                }
                Spacer(minLength: 0)
                if browsers.contains(where: { $0.id == browser.id }) {
                    Button("Sign out") { sharing.signOut(browser.id) }.buttonStyle(MenuBarButton())
                } else if sharing.facts.view == nil {
                    MenuBarNote("Not known now")
                } else {
                    MenuBarNote("Signed out")
                }
            }
            .padding(.vertical, 12)
        }
    }
}
