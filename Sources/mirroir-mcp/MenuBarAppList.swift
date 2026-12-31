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
// ABOUTME: The iPhone apps a connected app may open: one switch each, with + and − below, as System Settings lists apps.
// ABOUTME: Drawing and the edits of the list only; the caller stores what changed.

import HelperLib
import SwiftUI

struct MenuBarAppList: View {
    let apps: [CallerRules.ListedApp]
    let otherApps: Bool
    /// The iPhone apps macOS knows, to pick from; empty until they are read.
    let phoneApps: [PhoneApp]
    /// Brings the end of the list into view: the picker opens there, below what the window may show.
    let showEnd: () -> Void
    let change: ([CallerRules.ListedApp], Bool) -> Void
    @State var selected: String?

    /// `apps` with `name` added, or nil for a name that is empty, listed already, or of an app with a
    /// switch of its own: the App Store and Settings. An app is added to differ from the others.
    nonisolated static func adding(_ name: String, otherNames: [String] = [], to apps: [CallerRules.ListedApp],
                       otherApps: Bool) -> [CallerRules.ListedApp]? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let added = CallerRules.ListedApp(name, opens: !otherApps, otherNames: otherNames)
        guard !name.isEmpty, ownSwitch(name) == nil,
              !apps.contains(where: { $0.isNamed(name) || added.isNamed($0.name) }) else { return nil }
        return apps + [added]
    }

    /// What `typed` may add: the known apps it starts, then itself when none of them has that name.
    nonisolated static func choices(_ typed: String, among phoneApps: [PhoneApp], listed: [CallerRules.ListedApp]) -> [MenuBarAppChoice] {
        let taken = Set(listed.flatMap { [$0.name] + $0.otherNames }.map(AppNameKey.key))
        let switched = Set(([CallerRules.storeAppName] + SystemPhrases.live.settingsNames).map(AppNameKey.key))
        return MenuBarAppChoice.all(typed, among: phoneApps, except: taken.union(switched))
            .filter { $0 != .typed(typed.trimmingCharacters(in: .whitespacesAndNewlines)) || ownSwitch(typed) == nil }
    }

    /// The switch above the list that `name` follows, or nil.
    private nonisolated static func ownSwitch(_ name: String) -> String? {
        if AppNameKey.key(name) == AppNameKey.key(CallerRules.storeAppName) { return "Install apps" }
        return AppNameKey.contains(SystemPhrases.live.settingsNames, name) ? "Change settings" : nil
    }

    private func add(_ choice: MenuBarAppChoice) {
        let next: [CallerRules.ListedApp]?
        switch choice {
        case .known(let found):
            next = Self.adding(found.label, otherNames: found.app.names, to: apps, otherApps: otherApps)
        case .typed(let name):
            let app = PhoneAppCatalog.app(named: name, among: phoneApps)
            next = Self.adding(name, otherNames: app?.names ?? [], to: apps, otherApps: otherApps)
        }
        if let next {
            change(next, otherApps)
            selected = next.last?.name
        }
    }

    /// Why `name` is not added here, when it has a switch of its own.
    private static func note(_ name: String) -> String? {
        guard let owner = ownSwitch(name) else { return nil }
        return "That app follows “\(owner)” above."
    }

    /// Take `name` off the list.
    private func take(_ name: String) {
        change(apps.filter { $0.name != name }, otherApps)
        selected = nil
    }

    var body: some View {
        MenuBarAppBox(choices: { Self.choices($0, among: phoneApps, listed: apps) }, add: add,
                      note: Self.note, remove: selected.map { name in { take(name) } }, showEnd: showEnd) {
            row("All other apps", detail: apps.isEmpty ? "Every app on the iPhone." : "Every app not listed below.",
                isOn: otherApps) { change(apps, $0) }
            ForEach(apps, id: \.name) { app in
                MenuBarListLine()
                row(app.name, detail: nil, isOn: app.opens) { opens in
                    change(apps.map { $0.name == app.name ? .init($0.name, opens: opens, otherNames: $0.otherNames) : $0 }, otherApps)
                }
                .modifier(MenuBarSelectable(name: app.name, selected: $selected) { take(app.name) })
            }
        }
        // An app typed before macOS knew it, or before its apps were read, gets its other names here.
        .onChange(of: phoneApps, initial: true) {
            let complete = PhoneAppCatalog.completing(apps, among: phoneApps)
            if complete != apps { change(complete, otherApps) }
        }
    }

    private func row(_ name: String, detail: String?, isOn: Bool, set: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted) }
            }
            Spacer(minLength: 0)
            Toggle(name, isOn: Binding(get: { isOn }, set: set)).toggleStyle(MenuBarSwitch(name: name))
        }
        .padding(.horizontal, MenuBarAppChoice.inset).padding(.vertical, 8)
    }
}
