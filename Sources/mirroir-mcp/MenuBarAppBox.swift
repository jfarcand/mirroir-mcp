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
// ABOUTME: A list of iPhone apps with + and − below, as System Settings draws one: its frame, its field and its picker.
// ABOUTME: Both lists of the Permissions window are drawn in it; each brings its own rows and keeps its own rules.

import HelperLib
import SwiftUI

/// One row under the field: an app macOS knows, or the name as it was typed.
enum MenuBarAppChoice: Equatable {
    case known(PhoneAppCatalog.Suggestion)
    case typed(String)

    static let inset: CGFloat = 14
    static let height: CGFloat = 28
    /// Rows of the picker shown at once; half of one more says that it scrolls.
    static let shown: CGFloat = 6.5

    /// What `typed` may add: the known apps it starts, then itself when none of them has that name.
    /// - Parameter keys: the comparison keys of the names not to offer.
    static func all(_ typed: String, among phoneApps: [PhoneApp], except keys: Set<String>) -> [MenuBarAppChoice] {
        let free = keys.isEmpty ? phoneApps : phoneApps.filter { keys.isDisjoint(with: $0.keys) }
        let known = PhoneAppCatalog.suggestions(typed, among: free)
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = AppNameKey.key(name)
        let isKnown = known.contains { AppNameKey.key($0.label) == key }
        return known.map(MenuBarAppChoice.known) + (key.isEmpty || isKnown ? [] : [.typed(name)])
    }
}

struct MenuBarAppBox<Rows: View>: View {
    private let corner: CGFloat = 9

    let choices: (String) -> [MenuBarAppChoice]
    let add: (MenuBarAppChoice) -> Void
    /// Why the name being typed cannot be added, when it cannot.
    var note: (String) -> String? = { _ in nil }
    /// Takes the selected row off; nil while none is.
    let remove: (() -> Void)?
    /// Brings the end of the list into view: the picker opens there, below what the window may show.
    let showEnd: () -> Void
    @ViewBuilder let rows: Rows
    @State private var isAdding = false
    @State private var typed = ""
    /// The row Return adds, counted in `choices`.
    @State private var highlighted = 0
    @FocusState private var editsName: Bool

    private func pick(_ choice: MenuBarAppChoice) {
        add(choice)
        stopAdding()
    }

    private func addHighlighted() {
        let choices = choices(typed)
        if choices.indices.contains(highlighted) { return pick(choices[highlighted]) }
        // The note below says why that name is not added.
        if note(typed) == nil { stopAdding() }
    }

    private func stopAdding() {
        isAdding = false
        typed = ""
        highlighted = 0
    }

    private func move(_ step: Int, among count: Int) -> KeyPress.Result {
        highlighted = min(max(highlighted + step, 0), max(count - 1, 0))
        return .handled
    }

    var body: some View {
        // Once a drawing: each reading searches the whole list.
        let choices = isAdding ? self.choices(typed) : []
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                rows
                if isAdding {
                    MenuBarListLine()
                    TextField("Name of an app on the iPhone", text: $typed)
                        .textFieldStyle(.plain).focused($editsName)
                        .onSubmit(addHighlighted)
                        .onExitCommand(perform: stopAdding)
                        .onKeyPress(.downArrow) { move(1, among: choices.count) }
                        .onKeyPress(.upArrow) { move(-1, among: choices.count) }
                        .onChange(of: typed) { highlighted = 0 }
                        .onAppear { editsName = true }
                        .padding(.horizontal, MenuBarAppChoice.inset).padding(.vertical, 11)
                    if !choices.isEmpty { picker(choices) }
                }
                MenuBarListLine()
                HStack(spacing: 0) {
                    barButton("plus", "Add an app") { if isAdding { addHighlighted() } else { isAdding = true } }
                    Rectangle().fill(MenuBarStyle.line).frame(width: 1, height: 16)
                    barButton("minus", "Take the selected app off the list") { remove?() }.disabled(remove == nil)
                    Spacer()
                }
                .padding(.horizontal, 4)
            }
            .background(MenuBarStyle.field)
            .clipShape(RoundedRectangle(cornerRadius: corner))
            .overlay(RoundedRectangle(cornerRadius: corner).strokeBorder(MenuBarStyle.line))
            if isAdding, let note = note(typed) { MenuBarNote(note) }
        }
        .onChange(of: isAdding ? choices.count + 1 : 0) { _, rows in
            // On the next turn, once the picker has its height.
            if rows > 0 { Task { showEnd() } }
        }
    }

    private func picker(_ choices: [MenuBarAppChoice]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                        Button { pick(choice) } label: { choiceRow(choice, isHighlighted: index == highlighted) }
                            .buttonStyle(.plain).id(index)
                            .onHover { if $0 { highlighted = index } }
                    }
                }
            }
            .frame(height: min(CGFloat(choices.count), MenuBarAppChoice.shown) * MenuBarAppChoice.height)
            .onChange(of: highlighted) { scroll.scrollTo(highlighted) }
        }
    }

    private func choiceRow(_ choice: MenuBarAppChoice, isHighlighted: Bool) -> some View {
        let (title, detail): (String, String?) = switch choice {
        case .known(let found): (found.label, found.label == found.app.name ? nil : found.app.name)
        case .typed(let name): ("Add “\(name)”", "Not among the apps this Mac knows")
        }
        return HStack(spacing: 10) {
            Text(title).lineLimit(1)
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted).lineLimit(1) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, MenuBarAppChoice.inset).frame(height: MenuBarAppChoice.height)
        .background(isHighlighted ? MenuBarStyle.line : .clear)
        .contentShape(Rectangle())
    }

    private func barButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .frame(width: 32, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(MenuBarBarButton()).accessibilityLabel(label)
    }
}

/// The line between two rows.
struct MenuBarListLine: View {
    var body: some View {
        Rectangle().fill(MenuBarStyle.line).frame(height: 1).padding(.leading, MenuBarAppChoice.inset)
    }
}

/// A row that a click selects, for the − below.
struct MenuBarSelectable: ViewModifier {
    let name: String
    @Binding var selected: String?
    let remove: () -> Void

    func body(content: Content) -> some View {
        content
            .background(selected == name ? MenuBarStyle.line : .clear)
            .contentShape(Rectangle())
            .onTapGesture { selected = selected == name ? nil : name }
            .accessibilityAction(named: "Take \(name) off the list", remove)
    }
}

/// A + or − of a list, dim while it can do nothing.
struct MenuBarBarButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.6 : 1)
    }
}
