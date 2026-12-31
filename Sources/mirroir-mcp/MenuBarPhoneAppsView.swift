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
// ABOUTME: The Permissions window's page for the iPhone's apps: each opens, opens once the owner says so, or stays closed.
// ABOUTME: The rules hold for every app that uses the iPhone, and each click is stored at once in permissions.json.

import HelperLib
import SwiftUI

struct MenuBarPhoneAppsView: View {
    let rules: PhoneAppRules
    /// Whether mirroir may only look, so that no app opens whatever its rule.
    let looksOnly: Bool
    let phoneApps: [PhoneApp]
    /// Scrolls to the end of the page, where the list of apps grows.
    let showEnd: () -> Void
    let set: (_ app: String, _ rule: PhoneAppRules.Rule) -> Void
    @State private var selected: String?
    /// Apps set back to On here: they stay in the list until the page goes, in case that was a slip.
    @State private var kept: [String] = []

    /// The stored rules and the apps set back to On, by name.
    static func rows(_ rules: PhoneAppRules, kept: [String]) -> [PhoneAppRules.Listed] {
        let ids = Set(rules.apps.map(\.id))
        let on = kept.map { PhoneAppRules.Listed(name: $0, rule: .on) }.filter { !ids.contains($0.id) }
        return (rules.apps + on).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var rows: [PhoneAppRules.Listed] { Self.rows(rules, kept: kept) }

    private func add(_ choice: MenuBarAppChoice) {
        let name = switch choice {
        case .known(let found): found.label
        case .typed(let name): name
        }
        set(name, .ask)
        selected = name
    }

    private func choose(_ rule: PhoneAppRules.Rule, for name: String) {
        if rule == .on, !kept.contains(name) { kept.append(name) }
        set(name, rule)
    }

    private func remove(_ name: String) {
        kept.removeAll { $0 == name }
        set(name, .on)
        selected = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MenuBarTitle("iPhone apps")
            MenuBarNote("What opens on your iPhone, whichever app asks: those on this Mac and those you connected.")
            if let problem = rules.problem {
                MenuBarNote("\(problem). mirroir keeps the last rules it could read. Correct the file to change them here.",
                            color: MenuBarStyle.warning)
            } else {
                if looksOnly {
                    MenuBarNote("Right now no app opens: mirroir may only look at the iPhone. Change that under "
                        + "“\(MenuBarText.connectLocalApp)” in the menu.", color: MenuBarStyle.warning)
                }
                list
                MenuBarPairs([("Ask me", "This Mac shows you a window first, to allow or refuse."),
                              ("Off", "It never opens.")])
                MenuBarNote("Only apps on this Mac can ask you. An app that connects from elsewhere is refused.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var list: some View {
        MenuBarAppBox(choices: { MenuBarAppChoice.all($0, among: phoneApps, except: Set(rows.map(\.id))) }, add: add,
                      remove: selected.map { name in { remove(name) } }, showEnd: showEnd) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("All other apps")
                    Text(rows.isEmpty ? "Every app on the iPhone. Add one with +." : "Every app not listed below.")
                        .font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
                }
                Spacer(minLength: 0)
                Text("On").foregroundStyle(MenuBarStyle.muted)
            }
            .padding(.horizontal, MenuBarAppChoice.inset).padding(.vertical, 8)
            ForEach(rows) { app in
                MenuBarListLine()
                HStack(spacing: 20) {
                    Text(app.name).lineLimit(1)
                    Spacer(minLength: 0)
                    MenuBarSegments(label: app.name, options: [(.on, "On"), (.ask, "Ask me"), (.off, "Off")],
                                    selected: app.rule) { choose($0, for: app.name) }
                }
                .padding(.horizontal, MenuBarAppChoice.inset).padding(.vertical, 7)
                .modifier(MenuBarSelectable(name: app.name, selected: $selected) { remove(app.name) })
            }
        }
    }
}
