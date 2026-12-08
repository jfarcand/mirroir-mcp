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
// ABOUTME: Reads the notification banners on the Mac's screen through Accessibility, and presses one.
// ABOUTME: The live source walks Notification Center's tree; tests stand in a list.

import AppKit
import ApplicationServices
import Foundation
import HelperLib

/// A banner on the Mac's screen: Notification Center's banner or alert element.
struct NotificationBanner: Equatable, Sendable {
    /// The element's `AXIdentifier`.
    let id: String
    let app: String
    let title: String
    let subtitle: String
    let body: String
}

/// The banners on screen, and a press on one.
protocol NotificationBannerSource: Sendable {
    /// The banners showing now; nil when the source process is not running or
    /// its tree cannot be read.
    func banners() -> [NotificationBanner]?
    /// Press the banner `id` (its Accessibility press, the same as a click on
    /// it). Nil when no banner has that id; otherwise whether the press went through.
    func press(id: String) -> Bool?
}

/// Notification Center's banners, read from its Accessibility tree.
struct LiveNotificationBannerSource: NotificationBannerSource {
    let bundleID: String
    /// The subroles Notification Center gives a notification, one per style the
    /// app's notifications are set to on the Mac: Alerts stay until dismissed,
    /// Banners go away (macOS 27.2: an Alerts-style banner read 2026-11-27, a
    /// Banners-style one 2026-12-08, the same tree under each).
    static let bannerSubroles: Set<String> = ["AXNotificationCenterAlert", "AXNotificationCenterBanner"]
    /// How deep the walk goes: banners sit a few groups under a window.
    static let maxDepth = 12

    func banners() -> [NotificationBanner]? {
        alerts()?.map { Self.banner($0) }
    }

    func press(id: String) -> Bool? {
        guard let alert = alerts()?.first(where: { Self.string($0, "AXIdentifier") == id }) else { return nil }
        return AXUIElementPerformAction(alert, kAXPressAction as CFString) == .success
    }

    private func alerts() -> [AXUIElement]? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var found: [AXUIElement] = []
        func walk(_ element: AXUIElement, depth: Int) {
            guard depth <= Self.maxDepth else { return }
            if Self.bannerSubroles.contains(Self.string(element, kAXSubroleAttribute) ?? "") {
                found.append(element)
                return
            }
            for child in Self.children(element) { walk(child, depth: depth + 1) }
        }
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &windows) == .success
        else { return nil }
        for window in (windows as? [AXUIElement]) ?? [] { walk(window, depth: 0) }
        return found
    }

    /// The banner an alert element shows: its texts identified `title`,
    /// `subtitle` and `body`, and the app, the first part of its description.
    static func banner(_ alert: AXUIElement) -> NotificationBanner {
        var texts: [String: String] = [:]
        for child in children(alert) {
            if let id = string(child, "AXIdentifier"), !id.isEmpty {
                texts[id] = string(child, kAXValueAttribute) ?? ""
            }
        }
        let description = string(alert, kAXDescriptionAttribute) ?? ""
        let app = description.split(separator: ",", maxSplits: 1).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return NotificationBanner(id: string(alert, "AXIdentifier") ?? "", app: app,
                                  title: texts["title"] ?? "", subtitle: texts["subtitle"] ?? "",
                                  body: texts["body"] ?? "")
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success
        else { return [] }
        return (value as? [AXUIElement]) ?? []
    }
}
