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
// ABOUTME: Registers notifications and open_notification: the iPhone's notification banners on the Mac, and a press on one.
// ABOUTME: Only banners the iPhone's own notification store holds are listed or pressed; the Mac's stay private.

import Foundation
import HelperLib

/// Which banners are the iPhone's.
enum IPhoneNotifications {
    /// The banners `stored` holds, in screen order, and how many others there are.
    static func iPhoneOnly(_ banners: [NotificationBanner], stored: [StoredIPhoneNotification])
        -> (iPhone: [NotificationBanner], others: Int) {
        let iPhone = banners.filter { isIPhone($0, stored: stored) }
        return (iPhone, banners.count - iPhone.count)
    }

    /// A banner is the iPhone's when the store holds its text. Messaging apps
    /// put the sender in the title or the subtitle, so both are tried.
    static func isIPhone(_ banner: NotificationBanner, stored: [StoredIPhoneNotification]) -> Bool {
        IPhoneNotificationStore.matches(title: banner.title, body: banner.body, in: stored)
            || (!banner.subtitle.isEmpty
                && IPhoneNotificationStore.matches(title: banner.subtitle, body: banner.body, in: stored))
    }

    static func line(_ banner: NotificationBanner) -> String {
        let heading = [banner.title, banner.subtitle].filter { !$0.isEmpty }.joined(separator: " · ")
        return "- \(banner.app): \(heading)\(banner.body.isEmpty ? "" : " — \(banner.body)") [id: \(banner.id)]"
    }

    /// Why `policy` refuses to open `banner`, or nil when it may be pressed.
    /// Pressing a banner opens its app, so it passes the check `launch_app`
    /// passes under the app's name; a banner that names no app cannot be
    /// checked, and is refused while `blockedApps` or driving mode is set.
    static func openRefusal(_ banner: NotificationBanner, policy: PermissionPolicy) -> String? {
        guard !banner.app.isEmpty else {
            guard policy.restrictsApps else { return nil }
            return "The banner \(banner.id) names no app, so it cannot be checked against blockedApps or "
                + "driving.allowedApps and was not pressed. " + AgentInstruction.userDecides
        }
        if case .denied(let reason) = policy.checkAppLaunch(banner.app) { return reason }
        return nil
    }

    static func storeFailure(_ error: Error) -> String {
        "Could not read the iPhone's notification store (\(error)), so no banner can be told apart from "
            + "the Mac's own notifications and none is shown. The store is in the user's Library "
            + "(setting iphoneNotificationStore); the app running mirroir-mcp needs Full Disk Access to read it."
    }
}

extension MirroirMCP {

    static func registerNotificationTools(
        server: MCPServer,
        policy: PermissionPolicy,
        source: any NotificationBannerSource = LiveNotificationBannerSource(
            bundleID: EnvConfig.notificationCenterBundleID),
        store: @escaping @Sendable () throws -> [StoredIPhoneNotification] = {
            try IPhoneNotificationStore.delivered(under: URL(fileURLWithPath: EnvConfig.iphoneNotificationStore))
        }
    ) {
        server.registerTool(MCPToolDefinition(
            name: "notifications",
            description: """
                List the iPhone's notifications showing on the Mac right now: the banners \
                macOS shows for a few seconds when a push arrives (app, title, text, id). \
                Only banners the iPhone delivered are listed; the Mac's own notifications are \
                not shown. A banner that already went away is not listed: call this soon after \
                the push. open_notification opens one in iPhone Mirroring.
                """,
            inputSchema: ["type": .string("object"), "properties": .object([:])],
            handler: { _ in
                guard let banners = source.banners() else {
                    return .error("Could not read the notification banners: Notification Center "
                        + "(\(EnvConfig.notificationCenterBundleID)) is not running or its Accessibility "
                        + "tree cannot be read.")
                }
                let stored: [StoredIPhoneNotification]
                do { stored = try store() } catch { return .error(IPhoneNotifications.storeFailure(error)) }
                let split = IPhoneNotifications.iPhoneOnly(banners, stored: stored)
                let others = split.others == 0 ? "" : "\n\(split.others) other banner"
                    + "\(split.others == 1 ? " is" : "s are") not from the iPhone and not shown."
                guard !split.iPhone.isEmpty else {
                    return .text("No iPhone notification is showing on the Mac. Banners stay a few "
                        + "seconds; one that already went away is not listed.\(others)")
                }
                return .text("iPhone notifications showing on the Mac:\n"
                    + split.iPhone.map(IPhoneNotifications.line).joined(separator: "\n") + others)
            }
        ))

        server.registerTool(MCPToolDefinition(
            name: "open_notification",
            description: """
                Open an iPhone notification listed by notifications: presses its banner on the \
                Mac, which opens it on the iPhone in iPhone Mirroring, as a click on it would. \
                Refused for a banner that is not the iPhone's. Read the screen afterwards to see \
                where it landed.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([
                    "id": .object([
                        "type": .string("string"),
                        "description": .string("The banner's id from notifications"),
                    ]),
                ]),
                "required": .array([.string("id")]),
            ],
            handler: { args in
                guard let id = args["id"]?.asString(), !id.isEmpty else {
                    return .error("Missing required parameter: id (from notifications)")
                }
                guard let banner = source.banners()?.first(where: { $0.id == id }) else {
                    return .error("No banner with id \(id) is showing: banners go away after a few "
                        + "seconds. Nothing was pressed. Call notifications again.")
                }
                let stored: [StoredIPhoneNotification]
                do { stored = try store() } catch { return .error(IPhoneNotifications.storeFailure(error)) }
                guard IPhoneNotifications.isIPhone(banner, stored: stored) else {
                    return .error("The banner \(id) is not one the iPhone delivered, so it was not pressed.")
                }
                if let refusal = IPhoneNotifications.openRefusal(banner, policy: policy) {
                    return .error(refusal)
                }
                switch source.press(id: id) {
                case .some(true):
                    return .text("Opened the \(banner.app) notification: its banner was pressed, so iPhone "
                        + "Mirroring opens it on the iPhone. Read the screen to see where it landed.")
                case .some(false):
                    return .error("The \(banner.app) banner did not take the press. Nothing opened.")
                case .none:
                    return .error("The banner \(id) went away before it was pressed. Nothing opened.")
                }
            }
        ))
    }
}
