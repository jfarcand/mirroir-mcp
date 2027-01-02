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
// ABOUTME: The setup window of the menu bar app: draws RelayConsole's current step with buttons in place of keys.
// ABOUTME: Pair, confirm the account, agree to the certificate's terms, turn on the grants, copy the address.

import SwiftUI

/// The colours and sizes of mirroir's own windows, as the relay's site draws them.
enum MenuBarStyle {
    static let ground = Color(red: 0x2e / 255, green: 0x1f / 255, blue: 0x0f / 255)
    static let field = Color(red: 0x24 / 255, green: 0x1a / 255, blue: 0x0d / 255)
    static let line = Color(red: 0x4a / 255, green: 0x38 / 255, blue: 0x28 / 255)
    static let text = Color(red: 0xf5 / 255, green: 0xf0 / 255, blue: 0xeb / 255)
    static let muted = Color(red: 0xc8 / 255, green: 0xb8 / 255, blue: 0xa0 / 255)
    static let brand = Color(red: 0x4a / 255, green: 0xde / 255, blue: 0x80 / 255)
    static let onBrand = Color(red: 0x1a / 255, green: 0x10 / 255, blue: 0x08 / 255)
    static let warning = Color(red: 0xfb / 255, green: 0xbf / 255, blue: 0x24 / 255)
    static let windowSize = CGSize(width: 560, height: 440)
}

/// The window's current step.
struct MenuBarSetupView: View {
    @ObservedObject var session: MenuBarSession
    let copy: (String) -> Void
    let open: (String) -> Void
    let close: () -> Void
    @State private var agreed = false

    var body: some View {
        if let choice = session.planChoice, [.connect, .panel].contains(session.setup?.screen) {
            MenuBarPaymentView(choice: choice, stay: { session.planChoice = nil }, pay: {
                open(session.paymentPage)
                session.planChoice = nil
            })
        } else {
            page
        }
    }

    private var page: some View {
        MenuBarPage {
            if let frame = session.setup { step(frame) } else { ProgressView().controlSize(.small) }
        } footer: {
            if let frame = session.setup {
                if let position = frame.rail.firstIndex(where: { $0.status == .current }) {
                    Text("Step \(position + 1) of \(frame.rail.count)").foregroundStyle(MenuBarStyle.muted)
                }
                Spacer()
                buttons(frame)
            }
        }
    }

    // MARK: - What each step says

    @ViewBuilder
    private func step(_ frame: RelayConsoleSnapshot) -> some View {
        switch frame.screen {
        case .checks:
            MenuBarTitle("Checking this Mac")
            if let message = frame.message { MenuBarNote(MenuBarText.withoutKeys(message.text), color: MenuBarStyle.warning) }
            checks(frame.checks)
        case .pair:
            pair(frame)
        case .confirm:
            if let confirm = frame.confirm {
                MenuBarTitle("Pair with this account?")
                MenuBarPairs([("Account", confirm.account), ("Signed in with", confirm.provider), ("Relay", confirm.host)])
                MenuBarNote("The relay supplies this name, and this Mac cannot check it. If it is not yours, say no.")
            }
        case .terms:
            MenuBarTitle("Turn the relay on")
            if let terms = frame.terms {
                Text("This Mac gets its own address:")
                MenuBarCode(terms.hostname, size: 14)
                let authority = MenuBarText.authority(termsURL: terms.termsURL)
                MenuBarNote("\(authority) issues a certificate for it, so traffic stays private up to this Mac. "
                    + "The address then appears in public certificate logs. Knowing it lets nobody in.")
                Toggle(isOn: $agreed) { Text(verbatim: "I agree to the terms of \(authority)") }.toggleStyle(.checkbox)
            } else {
                ProgressView().controlSize(.small)
            }
        case .start:
            start(frame)
        case .connect, .panel, .guests:
            MenuBarTitle("Your iPhone is reachable")
            Text("In Claude or ChatGPT, add a connector with this address:")
            MenuBarCode(frame.mcpURL ?? "", size: 13)
            MenuBarNote("When the app asks for access, a code appears here on your Mac. mirroir stays in the menu bar.")
            Toggle(MenuBarText.openAtLogin, isOn: Binding(
                get: { session.facts.opensAtLogin },
                set: { on in session.change { try session.system.setOpensAtLogin(on) } })).toggleStyle(.checkbox)
            if let failure = session.facts.failure { MenuBarNote(failure, color: MenuBarStyle.warning) }
        }
    }

    @ViewBuilder
    private func pair(_ frame: RelayConsoleSnapshot) -> some View {
        MenuBarTitle("Type this code on the relay")
        if let pair = frame.pair {
            Text(verbatim: "Open \(pair.uri), sign in, then type:")
            MenuBarCode(pair.code, size: 32)
            MenuBarPairs([("Fingerprint", pair.fingerprint)])
            if let account = pair.approvedBy {
                MenuBarNote("Pairing this Mac with \(account)…")
            } else {
                MenuBarNote("Approve only if the page shows the same fingerprint.")
                if let notice = pair.notice { MenuBarNote(notice, color: MenuBarStyle.warning) }
            }
        } else {
            MenuBarNote(frame.message?.text ?? RelayConsoleText.askingForCode)
        }
    }

    @ViewBuilder
    private func start(_ frame: RelayConsoleSnapshot) -> some View {
        let missing = frame.checks.filter { $0.status == .fail && $0.fixURL != nil }
        MenuBarTitle(missing.isEmpty ? "Turning the relay on" : "Let mirroir see and tap the iPhone")
        if let message = frame.message { MenuBarNote(MenuBarText.withoutKeys(message.text), color: MenuBarStyle.warning) }
        if missing.isEmpty {
            MenuBarNote("This can take a minute. You can close this window.")
        } else {
            Text("macOS asks you to turn these on yourself. Switch on “\(ServeAppBundle.displayName)” on each page.")
        }
        if let start = frame.start {
            MenuBarRow(name: "On this Mac", detail: start.agent.detail, status: start.agent.status)
            MenuBarRow(name: "Relay", detail: start.tunnel.detail, status: start.tunnel.status)
            MenuBarRow(name: "Certificate", detail: start.certificate.detail, status: start.certificate.status)
        }
        checks(missing)
    }

    /// Checks, each with the button that opens its fix. Rows are named by their place in the frame.
    private func checks(_ shown: [RelayConsoleSnapshot.Check]) -> some View {
        ForEach(Array(shown.enumerated()), id: \.offset) { _, check in
            HStack {
                MenuBarRow(name: check.name, detail: check.status == .fail ? check.fixHint ?? check.detail : check.detail,
                           status: check.status)
                if let url = check.fixURL, check.status == .fail {
                    Button("Open Settings") { open(url) }.buttonStyle(MenuBarButton(primary: true))
                }
            }
        }
    }

    // MARK: - What each step offers

    @ViewBuilder
    private func buttons(_ frame: RelayConsoleSnapshot) -> some View {
        switch frame.screen {
        case .checks:
            Button(MenuBarText.notNow, action: close).buttonStyle(MenuBarButton())
            if frame.message?.kind == .error || frame.checks.contains(where: { $0.status == .fail }) {
                Button(MenuBarText.tryAgain) { session.send(.recheck) }.buttonStyle(MenuBarButton(primary: true))
            }
        case .pair:
            if let pair = frame.pair, pair.approvedBy == nil {
                Button("Copy the code") { session.send(.copy(.code)) }.buttonStyle(MenuBarButton())
                Button("Open the page") { session.send(.openPairPage) }.buttonStyle(MenuBarButton(primary: true))
            }
        case .confirm:
            Button("No") { session.send(.confirmNo) }.buttonStyle(MenuBarButton())
            Button("Yes, pair this Mac") { session.send(.confirmYes) }.buttonStyle(MenuBarButton(primary: true))
        case .terms:
            Button("Read the terms") { session.send(.openTerms) }.buttonStyle(MenuBarButton())
            Button("Turn on") { session.send(.acceptTerms) }.buttonStyle(MenuBarButton(primary: true))
                .disabled(!agreed || frame.terms == nil)
        case .start:
            if frame.message?.kind == .error {
                Button(MenuBarText.tryAgain) { session.send(.recheck) }.buttonStyle(MenuBarButton(primary: true))
            } else {
                Button("Check again") { session.send(.recheck) }.buttonStyle(MenuBarButton())
            }
        case .connect, .panel, .guests:
            Button(MenuBarText.done, action: close).buttonStyle(MenuBarButton())
            Button("Copy the address") { copy(frame.mcpURL ?? "") }.buttonStyle(MenuBarButton(primary: true))
        }
    }
}
