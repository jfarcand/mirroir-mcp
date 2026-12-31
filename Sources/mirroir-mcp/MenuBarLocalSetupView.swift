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
// ABOUTME: The window that sets mirroir up on this Mac: the two macOS permissions, what apps may do, then the apps.
// ABOUTME: Also the page that comes before pairing with the relay, while the relay is by invitation.

import SwiftUI

/// The window of `MenuBarLocalSetup`.
struct MenuBarLocalSetupView: View {
    static let size = CGSize(width: 560, height: 500)

    @ObservedObject var setup: MenuBarLocalSetup
    let open: (String) -> Void
    /// Copies the settings another app needs; false when they could not be made.
    let copySettings: () -> Bool
    /// Closes the window, with whether mirroir opens at login.
    let done: (_ opensAtLogin: Bool) -> Void
    let close: () -> Void
    @State var opensAtLogin: Bool
    @State private var copied = false
    /// The answer picked on the page, until Continue; looking only unless the owner says otherwise.
    @State private var choice: LocalAccess?

    var body: some View {
        MenuBarPage(size: Self.size) {
            switch setup.step {
            case .permissions: permissions
            case .access: access
            case .apps: apps
            }
        } footer: {
            if let position = setup.firstRun.firstIndex(of: setup.step) {
                Text("Step \(position + 1) of \(setup.firstRun.count)").foregroundStyle(MenuBarStyle.muted)
            }
            Spacer()
            switch setup.step {
            case .permissions:
                Button(MenuBarText.notNow, action: close).buttonStyle(MenuBarButton())
                if setup.failure != nil {
                    Button(MenuBarText.tryAgain) { setup.start() }.buttonStyle(MenuBarButton(primary: true))
                }
            case .access:
                if setup.isSavingAccess { ProgressView().controlSize(.small) }
                Button("Later") { setup.decideLater() }.buttonStyle(MenuBarButton()).disabled(setup.isSavingAccess)
                Button("Continue") { setup.choose(picked) }.buttonStyle(MenuBarButton(primary: true))
                    .disabled(setup.isSavingAccess)
            case .apps:
                Button(MenuBarText.done) { done(opensAtLogin) }.buttonStyle(MenuBarButton(primary: true))
            }
        }
    }

    // MARK: - The permissions

    @ViewBuilder
    private var permissions: some View {
        MenuBarTitle("Let mirroir see and tap the iPhone")
        if let failure = setup.failure {
            MenuBarNote(failure, color: MenuBarStyle.warning)
        } else {
            Text("macOS asks you to turn these on yourself. Each button opens the right page: switch on "
                + "“\(ServeAppBundle.displayName)” there.").fixedSize(horizontal: false, vertical: true)
            ForEach(setup.grants) { grant in
                MenuBarSettingRow(name: grant.pane.settingsName(), detail: Self.reason(for: grant.pane)) {
                    switch grant.isOn {
                    case true?: MenuBarDoneMark(text: "On")
                    case false?: Button("Open Settings") { open(grant.pane.url) }.buttonStyle(MenuBarButton(primary: true))
                    case nil: ProgressView().controlSize(.small)
                    }
                }
            }
            MenuBarNote(setup.grants.contains { $0.isOn == nil }
                ? "mirroir is starting. The first time can take a few minutes."
                : "This window moves on by itself when both are on.")
        }
    }

    private static func reason(for pane: PermissionGuidance.Pane) -> String {
        switch pane {
        case .accessibility: return "To tap, swipe and type in iPhone Mirroring"
        case .screenRecording: return "To read the iPhone’s screen"
        }
    }

    // MARK: - What the apps may do

    private var picked: LocalAccess { choice ?? (setup.access == .everything ? .everything : .lookOnly) }

    @ViewBuilder
    private var access: some View {
        MenuBarTitle("What may the apps on this Mac do?")
        Text("This is for every app you connect on this Mac.")
        Picker("What the apps may do", selection: Binding(get: { picked }, set: { choice = $0 })) {
            answer("Look at the screen only", "They read the iPhone and touch nothing.").tag(LocalAccess.lookOnly)
            answer("Look, tap and type", "They use the iPhone as you do: open and install apps, send, buy, change settings.")
                .tag(LocalAccess.everything)
        }
        .pickerStyle(.radioGroup).labelsHidden().disabled(setup.isSavingAccess)
        if let problem = setup.accessProblem { MenuBarNote(problem, color: MenuBarStyle.warning) }
        MenuBarNote("Later keeps them to looking only. You can change this under “\(MenuBarText.connectLocalApp)” in the menu.")
    }

    private func answer(_ name: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name)
            Text(detail).font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
        }
        .padding(.bottom, 8)
    }

    // MARK: - The apps

    @ViewBuilder
    private var apps: some View {
        MenuBarTitle("Connect the apps on this Mac")
        Text("Pick who may use the iPhone. No account is needed.")
        if setup.access != .custom {
            MenuBarSettingRow(name: "What they may do",
                              detail: setup.access == .everything ? "Look, tap and type" : "Look at the screen only") {
                Button("Change") { setup.changeAccess() }.buttonStyle(MenuBarButton())
            }
        }
        if let apps = setup.apps {
            ForEach(apps) { row($0) }
        } else {
            ProgressView().controlSize(.small)
        }
        MenuBarSettingRow(name: "Another app", detail: "Copy the settings it needs") {
            Button(copied ? "Copied" : "Copy") { copied = copySettings() }.buttonStyle(MenuBarButton())
        }
        Toggle("Open mirroir when I log in", isOn: $opensAtLogin).toggleStyle(.checkbox)
    }

    private func row(_ status: LocalAppStatus) -> some View {
        MenuBarSettingRow(name: status.app.name, detail: detail(of: status), isProblem: setup.problems[status.app] != nil) {
            switch status.state {
            case .connected: MenuBarDoneMark(text: "Connected")
            case .otherWay, .unreadable: EmptyView()
            case .notConnected:
                if setup.connecting.contains(status.app) {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Connect") { setup.connect(status.app) }.buttonStyle(MenuBarButton())
                        .accessibilityLabel("Connect \(status.app.name)")
                }
            }
        }
    }

    private func detail(of status: LocalAppStatus) -> String {
        if let problem = setup.problems[status.app] { return problem }
        switch status.state {
        case .notConnected: return "Found on this Mac"
        case .otherWay: return "Has its own mirroir settings, left as they are"
        case .unreadable: return "Its settings could not be read, so they are left as they are"
        case .connected:
            guard setup.connected.contains(status.app) else { return "Found on this Mac" }
            return status.app == .claude ? "Quit and reopen Claude to use it" : "Start a new session to use it"
        }
    }
}

/// A named setting, with its state or its button at the end of the line.
struct MenuBarSettingRow<Trailing: View>: View {
    let name: String
    let detail: String
    var isProblem = false
    @ViewBuilder let trailing: Trailing

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                    Text(detail).font(.system(size: 12))
                        .foregroundStyle(isProblem ? MenuBarStyle.warning : MenuBarStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                trailing
            }
            Rectangle().fill(MenuBarStyle.line).frame(height: 1)
        }
    }
}

/// Something that is done, said by a mark and a word.
struct MenuBarDoneMark: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(MenuBarStyle.brand)
    }
}

/// What turning the relay on shows on a Mac that is not paired, while the relay is by invitation.
struct MenuBarRelayInvitationView: View {
    let join: () -> Void
    let pair: () -> Void
    let close: () -> Void

    var body: some View {
        MenuBarPage {
            MenuBarTitle("The relay is in beta, by invitation")
            Text(MenuBarText.relayPitch).fixedSize(horizontal: false, vertical: true)
            MenuBarNote("Join the waitlist and we will write to you. mirroir keeps working on this Mac meanwhile.")
            MenuBarNote("Already approved? Sign in with the address you were invited at.")
        } footer: {
            Button(MenuBarText.notNow, action: close).buttonStyle(MenuBarButton())
            Spacer()
            Button("I have an invitation", action: pair).buttonStyle(MenuBarButton())
            Button("Join the waitlist", action: join).buttonStyle(MenuBarButton(primary: true))
        }
    }
}
