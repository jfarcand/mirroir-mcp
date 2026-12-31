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
// ABOUTME: The Permissions window: the iPhone's apps for every app that asks, then each connected app, its name and its rules.
// ABOUTME: Each click is stored at once through the session; the agent applies it to the app's next action.

import HelperLib
import SwiftUI

/// The Permissions page.
struct MenuBarPermissionsView: View {
    static let size = CGSize(width: 780, height: 720)
    private static let sidebarWidth: CGFloat = 206
    /// Names the page of the iPhone's apps among those of the connected apps.
    private static let phoneAppsID = "iphone-apps"

    @ObservedObject var session: MenuBarSession
    @State var selected: String?
    let remove: (ConnectedApp) -> Void
    let update: () -> Void

    private var apps: [ConnectedApp] { session.facts.apps }
    /// The connected app shown; nil while the page of the iPhone's apps is.
    private var app: ConnectedApp? { apps.first { $0.id == selected } }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(MenuBarStyle.line).frame(width: 1)
            page
        }
        .font(.system(size: 14))
        .foregroundStyle(MenuBarStyle.text)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(MenuBarStyle.ground)
        .environment(\.colorScheme, .dark)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("iPhone apps", detail: "For every app", id: nil)
            if !apps.isEmpty {
                Text("Connected apps").font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
                    .padding(EdgeInsets(top: 16, leading: 12, bottom: 6, trailing: 12))
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(apps) { row($0.name, detail: MenuBarModel.level(of: $0, session.facts), id: $0.id) }
                    }
                }
            }
        }
        .padding(.vertical, 20).padding(.horizontal, 10)
        .frame(width: Self.sidebarWidth, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(MenuBarStyle.field)
    }

    private func row(_ name: String, detail: String, id: String?) -> some View {
        let isSelected = id == app?.id
        return Button { selected = id } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                Text(detail)
                    .font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(isSelected ? MenuBarStyle.line : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            if session.facts.agentOutdated {
                HStack(spacing: 14) {
                    MenuBarNote("The background agent is older than this app and does not know these rules: "
                        + "they apply once it is updated.", color: MenuBarStyle.warning)
                    Button(MenuBarText.update, action: update).buttonStyle(MenuBarButton())
                }
                .padding(EdgeInsets(top: 20, leading: 28, bottom: 0, trailing: 28))
            }
            ScrollViewReader { scroll in
                ScrollView {
                    content(showEnd: { scroll.scrollTo(app?.id ?? Self.phoneAppsID, anchor: .bottom) })
                        .disabled(session.facts.agentOutdated)
                        .padding(EdgeInsets(top: 24, leading: 28, bottom: 20, trailing: 28))
                        // A new app, a new draft of its name.
                        .id(app?.id ?? Self.phoneAppsID)
                }
            }
            Rectangle().fill(MenuBarStyle.line).frame(height: 1).padding(.horizontal, 28)
            HStack {
                if let failure = session.facts.failure {
                    MenuBarNote(failure, color: MenuBarStyle.warning)
                } else if !session.facts.agentOutdated {
                    MenuBarNote("Changes apply to the next action.")
                }
                Spacer()
                if let app {
                    Button(MenuBarText.remove(app.name)) { remove(app) }.buttonStyle(MenuBarButton()).lineLimit(1)
                }
            }
            .padding(EdgeInsets(top: 14, leading: 28, bottom: 20, trailing: 28))
        }
    }

    @ViewBuilder
    private func content(showEnd: @escaping () -> Void) -> some View {
        if let app {
            MenuBarAppAccessView(app: app, phoneApps: session.phoneApps, showEnd: showEnd,
                                 save: { session.setAccess($0, for: app.id) })
        } else {
            MenuBarPhoneAppsView(rules: session.facts.phoneAppRules,
                                 looksOnly: [.undecided, .lookOnly].contains(session.facts.localAccess),
                                 phoneApps: session.phoneApps, showEnd: showEnd,
                                 set: { session.setPhoneAppRule($1, for: $0) })
        }
    }
}

/// One app's name and rules.
struct MenuBarAppAccessView: View {
    private static let nameWidth: CGFloat = 290
    /// Longest name kept, in characters.
    private static let maxName = 40

    let app: ConnectedApp
    let phoneApps: [PhoneApp]
    /// Scrolls to the end of the page, where the list of apps grows.
    let showEnd: () -> Void
    let save: (AppAccess) -> Void
    @State private var name: String
    @FocusState private var editsName: Bool

    init(app: ConnectedApp, phoneApps: [PhoneApp], showEnd: @escaping () -> Void, save: @escaping (AppAccess) -> Void) {
        self.app = app
        self.phoneApps = phoneApps
        self.showEnd = showEnd
        self.save = save
        _name = State(initialValue: app.name)
    }

    private var rules: CallerRules { app.access.rules }

    private func setRules(_ change: (inout CallerRules) -> Void) {
        var access = app.access
        change(&access.rules)
        save(access)
    }

    /// What `app` may do, under the name `text`; an empty text gives it back its own name.
    static func access(of app: ConnectedApp, named text: String) -> AppAccess {
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxName))
        var access = app.access
        access.name = trimmed.isEmpty || trimmed == app.selfName ? nil : trimmed
        return access
    }

    /// Saves the name as it is typed, like every other choice here, and leaves the field alone.
    private func saveName() {
        let access = Self.access(of: app, named: name)
        if access != app.access { save(access) }
    }

    /// Shows the name as it was saved, once the owner is done with the field.
    private func showSavedName() {
        saveName()
        name = Self.access(of: app, named: name).name ?? app.selfName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Name").font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
                TextField("Name", text: $name)
                    .modifier(MenuBarField())
                    .frame(width: Self.nameWidth)
                    .focused($editsName)
                    .onSubmit(showSavedName)
                    .onChange(of: name) { saveName() }
                    .onChange(of: editsName) { _, editing in if !editing { showSavedName() } }
                MenuBarNote(app.isViewer ? "The page that shows this iPhone live in your browser."
                    : "It calls itself \(app.selfName) and signs in from \(app.host).")
            }
            MenuBarAccessChoice(rules: rules, showsChoices: true) { next in setRules { $0 = next } }
            if rules.level == .chosen { choices }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(spacing: 0) {
                row("Tap and type", "Off, it can only look.", \.tapAndType)
                row("Install apps", "Off keeps the App Store closed.", \.installApps)
                row("Read copied text", "What was last copied on the iPhone.", \.readCopiedText)
                row("Read notifications", "Those the iPhone shows on this Mac.", \.readNotifications)
                row("Change settings", "The Settings app, airplane mode, Wi-Fi and cellular data.", \.changeSettings)
            }
            VStack(alignment: .leading, spacing: 10) {
                MenuBarHeading("Apps it may open")
                MenuBarNote("It sees whatever is on the screen and can use the app that is open. "
                    + "A link inside an app can still open another.")
                MenuBarAppList(apps: rules.apps, otherApps: rules.otherApps, phoneApps: phoneApps, showEnd: showEnd) { apps, otherApps in
                    setRules { ($0.apps, $0.otherApps) = (apps, otherApps) }
                }
            }
        }
    }

    private func row(_ title: String, _ detail: String, _ value: WritableKeyPath<CallerRules, Bool>) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(MenuBarStyle.line).frame(height: 1)
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(detail).font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
                }
                Spacer(minLength: 0)
                Toggle(title, isOn: Binding(get: { rules[keyPath: value] },
                                            set: { on in setRules { $0[keyPath: value] = on } }))
                    .toggleStyle(MenuBarSwitch(name: title))
            }
            .padding(.vertical, 9)
        }
    }
}
