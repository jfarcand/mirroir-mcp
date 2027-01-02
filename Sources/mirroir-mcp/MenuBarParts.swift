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
// ABOUTME: The pieces the menu bar app's windows share: the page, titles, codes, rows and buttons, and the approval page.
// ABOUTME: Drawing only: each takes its values and calls back; none reads the system.

import SwiftUI

/// A window's page: its content above, one line of buttons below.
struct MenuBarPage<Content: View, Footer: View>: View {
    var size = MenuBarStyle.windowSize
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
            Spacer(minLength: 0)
            HStack(spacing: 12) { footer }
        }
        .font(.system(size: 14))
        .foregroundStyle(MenuBarStyle.text)
        .padding(EdgeInsets(top: 26, leading: 34, bottom: 26, trailing: 34))
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(MenuBarStyle.ground)
        .environment(\.colorScheme, .dark)
    }
}

struct MenuBarTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }
}

struct MenuBarNote: View {
    let text: String
    let color: Color
    init(_ text: String, color: Color = MenuBarStyle.muted) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text).foregroundStyle(color).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }
}

/// A code or an address, to read or select.
struct MenuBarCode: View {
    let text: String
    let size: CGFloat
    init(_ text: String, size: CGFloat) {
        self.text = text
        self.size = size
    }

    var body: some View {
        Text(text)
            .font(.system(size: size, design: .monospaced)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity).padding(12)
            .background(MenuBarStyle.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MenuBarStyle.line))
    }
}

/// Names and their values, in two columns.
struct MenuBarPairs: View {
    let rows: [(String, String)]
    init(_ rows: [(String, String)]) { self.rows = rows }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
            ForEach(rows, id: \.0) { row in
                GridRow {
                    Text(row.0).foregroundStyle(MenuBarStyle.muted)
                    Text(row.1).textSelection(.enabled)
                }
            }
        }
    }
}

/// A named state, with a mark whose shape says it as well as its colour.
struct MenuBarRow: View {
    let name: String
    let detail: String
    let status: RelayConsoleSnapshot.Status

    private var mark: (symbol: String, color: Color, word: String) {
        switch status {
        case .ok: return ("checkmark.circle.fill", MenuBarStyle.brand, "done")
        case .fail: return ("exclamationmark.triangle.fill", MenuBarStyle.warning, "to fix")
        case .wait: return ("circle.dotted", MenuBarStyle.muted, "working")
        case .info: return ("info.circle", MenuBarStyle.muted, "note")
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: mark.symbol).foregroundStyle(mark.color).accessibilityLabel(mark.word)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(detail).font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

struct MenuBarButton: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var isEnabled

    private static let disabledOpacity = 0.45
    private static let pressedOpacity = 0.8

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 16).padding(.vertical, 8)
            .foregroundStyle(primary ? MenuBarStyle.onBrand : MenuBarStyle.text)
            .background(primary ? MenuBarStyle.brand : .clear, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(primary ? .clear : MenuBarStyle.muted))
            .opacity(!isEnabled ? Self.disabledOpacity : configuration.isPressed ? Self.pressedOpacity : 1)
    }
}

/// A waiting request: who asks, and the code to put in the browser that asked. There is no
/// button that allows it: only the code, typed there, does.
struct MenuBarRequestView: View {
    static let size = CGSize(width: 560, height: 520)

    @ObservedObject var session: MenuBarSession
    let code: String
    let copy: (String) -> Void
    let close: () -> Void
    /// The request as it was while it waited, and the apps that had access then.
    @State private var asked: RelayConsoleSnapshot.Pending?
    @State private var known: Set<String> = []

    /// A guest's code is on screen: the owner reads that one out, so this one must not be beside it.
    private var isHidden: Bool { session.facts.sharing.isLettingIn }

    private var request: RelayConsoleSnapshot.Pending? {
        session.facts.panel?.pending.first { $0.code == code }
    }

    /// The app this request let in, once it has its access.
    private var allowed: ConnectedApp? {
        asked.flatMap { MenuBarModel.app(letInBy: $0, known: known, session.facts) }
    }

    var body: some View {
        MenuBarPage(size: Self.size) {
            if isHidden {
                MenuBarTitle(MenuBarText.asks())
                MenuBarNote(MenuBarSharingText.codeHidden, color: MenuBarStyle.text)
            } else if let request {
                MenuBarTitle(MenuBarText.asks())
                MenuBarPairs([("Calls itself", request.client), ("Returns to", request.host), ("Asked from", request.address)])
                MenuBarNote("The app chose its name, and mirroir cannot check it.")
                if let rules = session.rules(ofRequest: request.code) {
                    MenuBarAccessChoice(rules: rules) { session.choose($0, code: request.code) }
                }
                Text("To allow it, put this code in the browser page that opened:")
                MenuBarCode(request.code, size: 32)
                MenuBarNote("Never give this code to anyone or type it on a page someone sent you.")
            } else if let allowed {
                MenuBarTitle(MenuBarText.hasAccess(allowed.name))
                MenuBarNote(MenuBarText.accessGiven(MenuBarModel.level(of: allowed, session.facts)))
            } else {
                MenuBarTitle("This request is over")
                MenuBarNote("It was refused, or waited too long. The menu shows which apps have access.")
            }
        } footer: {
            Spacer()
            if !isHidden, let request {
                Button("Refuse") {
                    session.refuse(code: request.code)
                    close()
                }.buttonStyle(MenuBarButton())
                Button("Copy the code") { copy(request.code) }.buttonStyle(MenuBarButton(primary: true))
            } else {
                Button(MenuBarText.done, action: close).buttonStyle(MenuBarButton(primary: true))
            }
        }
        .onAppear {
            asked = request
            known = Set(session.facts.panel?.allowed.map(\.id) ?? [])
        }
    }
}
