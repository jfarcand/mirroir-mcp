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
// ABOUTME: Turns the menu's items into an NSMenu: native items, and two drawn rows for a notice and the relay's switch.
// ABOUTME: Every click goes to one handler as a MenuBarAction; nothing here reads or changes the system.

import AppKit
import SwiftUI

/// Builds the menu bar app's NSMenu.
@MainActor
enum MenuBarMenu {

    static let width: CGFloat = 310
    /// The margin beside a native item's text in a menu with no check mark.
    static let margin: CGFloat = 16

    /// Fill `menu` with `items`; a click calls `perform`.
    static func fill(_ menu: NSMenu, with items: [MenuBarItem], perform: @escaping (MenuBarAction) -> Void) {
        menu.removeAllItems()
        let leading = leading(of: items)
        for item in items { menu.addItem(native(item, in: menu, leading: leading, perform: perform)) }
    }

    /// Where the drawn rows' text starts, so that it lines up with the native items: a menu with
    /// a checked item moves every native title right, to make room for the check marks.
    static func leading(of items: [MenuBarItem]) -> CGFloat {
        let isChecked = items.contains { item in
            if case .toggle(_, let isOn, _) = item { return isOn }
            return false
        }
        return isChecked ? margin + checkMarkWidth() : margin
    }

    /// The room this macOS makes for check marks: how much wider a menu gets once its item is checked.
    private static func checkMarkWidth() -> CGFloat {
        let menu = NSMenu()
        let item = NSMenuItem(title: MenuBarText.openAtLogin, action: nil, keyEquivalent: "")
        menu.addItem(item)
        let unchecked = menu.size.width
        item.state = .on
        return max(0, menu.size.width - unchecked)
    }

    private static func native(_ item: MenuBarItem, in menu: NSMenu, leading: CGFloat,
                               perform: @escaping (MenuBarAction) -> Void) -> NSMenuItem {
        switch item {
        case .separator:
            return .separator()
        case .notice(let notice):
            return hosting(MenuBarNoticeView(notice: notice) { [weak menu] action in
                menu?.cancelTracking()
                perform(action)
            })
        case .relay(let detail, let isOn):
            return hosting(MenuBarRelayView(detail: detail, isOn: isOn, leading: leading) { [weak menu] on in
                menu?.cancelTracking()
                perform(.setRelay(on: on))
            })
        case .fact(let name, let value, let tone):
            return hosting(MenuBarFactView(name: name, value: value, tone: tone, leading: leading))
        case .command(let title, let subtitle, let key, let action):
            let native = MenuBarActionItem(title: title, key: key) { perform(action) }
            native.showSubtitle(subtitle)
            return native
        case .toggle(let title, let isOn, let action):
            let native = MenuBarActionItem(title: title, key: "") { perform(action) }
            native.state = isOn ? .on : .off
            return native
        case .app(let app, let name, let level):
            return submenu(of: app, name: name, level: level, perform: perform)
        case .person(let person):
            return submenu(of: person, perform: perform)
        case .heading(let title):
            return .sectionHeader(title: title)
        }
    }

    private static func submenu(of app: RelayConsoleSnapshot.Allowed, name: String, level: String?,
                                perform: @escaping (MenuBarAction) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
        item.showSubtitle(level ?? MenuBarText.lastUsed(app.renewed))
        let menu = NSMenu(title: name)
        menu.autoenablesItems = false
        for line in [MenuBarText.signsInFrom(app.host), MenuBarText.allowed(app.since), MenuBarText.lastUsed(app.renewed)] {
            let fact = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            fact.isEnabled = false
            menu.addItem(fact)
        }
        menu.addItem(.separator())
        menu.addItem(MenuBarActionItem(title: MenuBarText.permissions, key: "") {
            perform(.showPermissions(grantID: app.id))
        })
        menu.addItem(MenuBarActionItem(title: MenuBarText.remove(name), key: "") {
            perform(.removeApp(grantID: app.id, name: name))
        })
        item.submenu = menu
        return item
    }

    private static func submenu(of person: MenuBarItem.Person, perform: @escaping (MenuBarAction) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: person.name, action: nil, keyEquivalent: "")
        item.showSubtitle(person.detail)
        let menu = NSMenu(title: person.name)
        menu.autoenablesItems = false
        for line in person.facts {
            let fact = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            fact.isEnabled = false
            menu.addItem(fact)
        }
        for group in person.groups {
            menu.addItem(.separator())
            for command in group { menu.addItem(MenuBarActionItem(title: command.title, key: "") { perform(command.action) }) }
        }
        item.submenu = menu
        return item
    }

    private static func hosting(_ view: some View) -> NSMenuItem {
        let item = NSMenuItem()
        // Measured at the menu's width, where the text wraps as it will be drawn.
        let height = NSHostingView(rootView: view.frame(width: width)).fittingSize.height
        let host = NSHostingView(rootView: view.frame(minWidth: width, maxWidth: .infinity))
        host.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
        // A menu grows to its widest item; the drawn rows grow with it.
        host.autoresizingMask = .width
        item.view = host
        return item
    }
}

/// A menu item that calls a closure when chosen.
@MainActor
final class MenuBarActionItem: NSMenuItem {
    private let chosen: () -> Void

    init(title: String, key: String, chosen: @escaping () -> Void) {
        self.chosen = chosen
        super.init(title: title, action: #selector(choose), keyEquivalent: key)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        preconditionFailure("the menu is built in code")
    }

    @objc private func choose() { chosen() }
}

extension NSMenuItem {
    /// Show `text` under the title, on a macOS that draws subtitles.
    func showSubtitle(_ text: String?) {
        guard let text, #available(macOS 14.4, *) else { return }
        subtitle = text
    }
}

/// Something that waits for the person, with the button that deals with it and sometimes a lesser one.
struct MenuBarNoticeView: View {
    let notice: MenuBarItem.Notice
    let act: (MenuBarAction) -> Void

    private var tint: Color { notice.kind == .request ? .green : .yellow }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(notice.title).font(.system(size: 13, weight: .semibold))
            Text(notice.text).font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(notice.button) { act(notice.action) }.buttonStyle(MenuBarNoticeButton(fill: tint))
                if let second = notice.second {
                    Button(second.title) { act(second.action) }.buttonStyle(MenuBarNoticeButton(fill: nil))
                }
            }
            .padding(.top, 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint))
        .padding(.horizontal, 8).padding(.vertical, 4)
    }
}

/// A fact and its value. A view, because AppKit greys an item nobody can choose.
struct MenuBarFactView: View {
    let name: String
    let value: String
    let tone: MenuBarItem.Tone
    let leading: CGFloat

    private var color: Color {
        switch tone {
        case .plain: return .secondary
        case .good: return .green
        case .warning: return .orange
        }
    }

    var body: some View {
        HStack {
            Text(name)
            Spacer()
            Text(value).foregroundStyle(color).lineLimit(1)
        }
        .font(.system(size: 13))
        .padding(.leading, leading).padding(.trailing, MenuBarMenu.margin).padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// The relay's row: its state, and the switch when there is something to switch.
struct MenuBarRelayView: View {
    let detail: String
    let isOn: Bool?
    let leading: CGFloat
    let change: (Bool) -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(MenuBarText.relay).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let isOn {
                Toggle(MenuBarText.relay, isOn: Binding(get: { isOn }, set: { change($0) }))
                    .toggleStyle(MenuBarSwitch(name: MenuBarText.relay))
            }
        }
        .padding(.leading, leading).padding(.trailing, MenuBarMenu.margin).padding(.vertical, 5)
    }
}

/// A notice's button. Drawn here because AppKit greys its own while another app is in front,
/// which is always the case when the menu opens.
struct MenuBarNoticeButton: ButtonStyle {
    /// Nil for an outline.
    let fill: Color?
    private static let pressedOpacity = 0.75

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(fill == nil ? Color.primary : .black)
            .padding(.horizontal, 11).padding(.vertical, 4)
            .background(fill ?? .clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(fill == nil ? Color.secondary : .clear))
            .opacity(configuration.isPressed ? Self.pressedOpacity : 1)
    }
}

/// A switch, drawn for the same reason; a real button, so VoiceOver and the keyboard reach it.
struct MenuBarSwitch: ToggleStyle {
    /// What VoiceOver calls it.
    let name: String
    private static let size = CGSize(width: 38, height: 22)
    private static let inset: CGFloat = 2

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? Color.green : Color.gray)
                .frame(width: Self.size.width, height: Self.size.height)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).padding(Self.inset)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(configuration.isOn ? "on" : "off")
        .accessibilityAddTraits(.isToggle)
    }
}
