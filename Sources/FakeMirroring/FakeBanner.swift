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
// ABOUTME: Shows a notification banner at the top right of the Mac's screen when a test asks, like an iPhone push.
// ABOUTME: Its Accessibility element has the shape of a Notification Center alert, so the notification tools can be tested.

import AppKit
import Foundation

/// Posts a banner the way macOS shows an iPhone notification: a small panel at
/// the top right of the screen that goes away after a few seconds.
///
/// A test posts the distributed notification `postNotification` with the
/// banner's app, title, body, identifier and style. The banner's Accessibility
/// element is an `AXGroup` with the `AXNotificationCenterAlert` subrole, or
/// `AXNotificationCenterBanner` for the `banner` style, the identifier as
/// `AXIdentifier` and its parts, comma separated, as its description; Press,
/// Show Details, Show and Close actions; and static texts identified `title`,
/// `subtitle` and `body`, then the time, unidentified. That is the shape
/// Notification Center gave real banners on macOS 27.2 (an Alerts-style app read
/// 2026-11-27, a Banners-style app 2026-12-08).
/// Pressing it opens the app on the fake phone, as a real one opens it in Mirroring.
@MainActor
final class FakeBanner {

    nonisolated static let postNotification = Notification.Name("com.jfarcand.FakeMirroring.notify")
    nonisolated static let appKey = "app"
    nonisolated static let titleKey = "title"
    nonisolated static let subtitleKey = "subtitle"
    nonisolated static let bodyKey = "body"
    nonisolated static let idKey = "id"
    /// `banner` for an app whose notifications are set to Banners; anything
    /// else, or none, is the Alerts style.
    nonisolated static let styleKey = "style"
    nonisolated static let bannerStyle = "banner"
    /// Seconds the banner stays up (default `defaultSeconds`).
    nonisolated static let secondsKey = "seconds"
    nonisolated static let defaultSeconds = 8.0

    static let size = NSSize(width: 360, height: 76)
    static let margin: CGFloat = 12

    private var panels: [String: NSPanel] = [:]
    /// Opens `app` on the fake phone; false when no pack has that name.
    private let open: (String) -> Bool

    init(open: @escaping (String) -> Bool) {
        self.open = open
        DistributedNotificationCenter.default().addObserver(
            forName: Self.postNotification, object: nil, queue: .main
        ) { [weak self] note in
            let info = note.userInfo ?? [:]
            guard let app = info[Self.appKey] as? String, !app.isEmpty else { return }
            let content = BannerContent(
                id: (info[Self.idKey] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString,
                app: app,
                title: info[Self.titleKey] as? String ?? "",
                subtitle: info[Self.subtitleKey] as? String ?? "",
                body: info[Self.bodyKey] as? String ?? "",
                subrole: info[Self.styleKey] as? String == Self.bannerStyle
                    ? BannerContent.bannerSubrole : BannerContent.alertSubrole)
            let seconds = (info[Self.secondsKey] as? String).flatMap(Double.init) ?? Self.defaultSeconds
            MainActor.assumeIsolated { self?.show(content, seconds: seconds) }
        }
    }

    private func show(_ content: BannerContent, seconds: Double) {
        dismiss(content.id)
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let stacked = CGFloat(panels.count) * (Self.size.height + Self.margin / 2)
        let origin = NSPoint(x: visible.maxX - Self.size.width - Self.margin,
                             y: visible.maxY - Self.size.height - Self.margin - stacked)
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let id = content.id
        panel.contentView = FakeBannerView(
            frame: NSRect(origin: .zero, size: Self.size), content: content,
            press: { [weak self] in
                guard let self else { return false }
                let opened = self.open(content.app)
                self.dismiss(id)
                return opened
            },
            close: { [weak self] in self?.dismiss(id) })
        panel.orderFrontRegardless()
        panels[id] = panel
        FileHandle.standardError.write(Data("[FakeMirroring] banner \(id) from \(content.app)\n".utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.dismiss(id)
        }
    }

    private func dismiss(_ id: String) {
        panels.removeValue(forKey: id)?.close()
    }
}

struct BannerContent {
    let id: String
    let app: String
    let title: String
    let subtitle: String
    let body: String
    let subrole: String

    /// Notification Center's subrole for an Alerts-style and a Banners-style notification.
    static let alertSubrole = "AXNotificationCenterAlert"
    static let bannerSubrole = "AXNotificationCenterBanner"

    /// The banner's description: its parts, comma separated, the app first.
    var accessibilityDescription: String {
        [app, title, subtitle, body, Self.time].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// What the banner says for its age.
    static let time = "now"
}

/// The banner's picture and its Accessibility element.
final class FakeBannerView: NSView {
    private let content: BannerContent
    private let press: () -> Bool
    private let close: () -> Void

    init(frame: NSRect, content: BannerContent, press: @escaping () -> Bool, close: @escaping () -> Void) {
        self.content = content
        self.press = press
        self.close = close
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.backgroundColor = NSColor(calibratedWhite: 0.93, alpha: 0.97).cgColor
        let width = frame.width - 32
        addLabel(content.title, id: "title", font: .boldSystemFont(ofSize: 13), y: frame.height - 26, width: width - 50)
        addLabel(content.subtitle, id: "subtitle", font: .systemFont(ofSize: 12), y: frame.height - 44, width: width)
        addLabel(content.body, id: "body", font: .systemFont(ofSize: 13), y: frame.height - 64, width: width)
        let time = addLabel(BannerContent.time, id: nil, font: .systemFont(ofSize: 11), y: frame.height - 26, width: 40)
        time.frame.origin.x = frame.width - 56
        time.textColor = .darkGray
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    private func addLabel(_ text: String, id: String?, font: NSFont, y: CGFloat, width: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = .black
        label.lineBreakMode = .byTruncatingTail
        label.frame = NSRect(x: 16, y: y, width: width, height: 18)
        if let id { label.setAccessibilityIdentifier(id) }
        addSubview(label)
        return label
    }

    override func mouseDown(with event: NSEvent) { _ = press() }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        NSAccessibility.Subrole(rawValue: content.subrole)
    }
    override func accessibilityIdentifier() -> String { content.id }
    override func accessibilityLabel() -> String? { content.accessibilityDescription }
    override func accessibilityPerformPress() -> Bool { press() }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: "Show Details") { [weak self] in self?.press() ?? false },
         NSAccessibilityCustomAction(name: "Show") { [weak self] in self?.press() ?? false },
         NSAccessibilityCustomAction(name: "Close") { [weak self] in self?.close(); return true }]
    }
}
