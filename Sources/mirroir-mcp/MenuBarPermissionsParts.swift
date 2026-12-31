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
// ABOUTME: The controls the Permissions page and the request window share: the level, segments, and the list of iPhone apps.
// ABOUTME: Drawing only: each takes its values and calls back.

import HelperLib
import SwiftUI

struct MenuBarHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
    }
}

/// Everything, look only, or choose, with what the choice means.
struct MenuBarAccessChoice: View {
    let rules: CallerRules
    /// Whether each choice shows right below, which then says it all.
    var showsChoices = false
    let choose: (CallerRules) -> Void

    private var meaning: String {
        switch rules.level {
        case .everything: return "Everything this Mac allows mirroir to do: see the screen, tap, type and open any app."
        case .lookOnly: return "It sees the screen and reads its text. It cannot tap, type or open anything."
        case .removed: return "Its access was removed."
        case .chosen: return "It taps, types and opens apps, except Settings and the App Store. Change that in Permissions once it is allowed."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            MenuBarHeading("What it may do")
            MenuBarSegments(label: "What it may do",
                            options: [(.everything, "Everything"), (.lookOnly, "Look only"), (.chosen, "Choose")],
                            selected: rules.level) { level in
                var next = rules
                next.level = level
                choose(next)
            }
            if rules.level != .chosen || !showsChoices { MenuBarNote(meaning) }
        }
    }
}

/// One of a few, all in view.
struct MenuBarSegments<Value: Hashable>: View {
    let label: String
    let options: [(Value, String)]
    let selected: Value
    let choose: (Value) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, title in
                Button { choose(value) } label: {
                    Text(title)
                        .fontWeight(value == selected ? .semibold : .regular)
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .foregroundStyle(value == selected ? MenuBarStyle.onBrand : MenuBarStyle.text)
                        .background(value == selected ? MenuBarStyle.brand : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(value == selected ? .isSelected : [])
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(MenuBarStyle.muted))
        .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

struct MenuBarField: ViewModifier {
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(MenuBarStyle.field, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(MenuBarStyle.muted))
    }
}
