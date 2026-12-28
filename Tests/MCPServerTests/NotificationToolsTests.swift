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
// ABOUTME: Tests notifications and open_notification (carnet#94) with a stand-in banner list and store.
// ABOUTME: The Mac's own banners are never listed or pressed, and an unreadable store lists nothing.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class NotificationToolsTests: XCTestCase {

    private final class StubBanners: NotificationBannerSource, @unchecked Sendable {
        var shown: [NotificationBanner]?
        var pressed: [String] = []
        var pressWorks = true
        init(_ shown: [NotificationBanner]?) { self.shown = shown }
        func banners() -> [NotificationBanner]? { shown }
        func press(id: String) -> Bool? {
            guard shown?.contains(where: { $0.id == id }) == true else { return nil }
            pressed.append(id)
            return pressWorks
        }
    }

    private struct StoreUnreadable: Error, CustomStringConvertible {
        var description: String { "Operation not permitted" }
    }

    private let instagram = NotificationBanner(id: "IG-1", app: "Instagram", title: "alex.photo", subtitle: "",
                                               body: "liked your reel")
    private let mail = NotificationBanner(id: "MAC-1", app: "Mail", title: "Bob", subtitle: "", body: "Invoice")
    private let stored = [StoredIPhoneNotification(title: "", sender: "alex.photo", message: "liked your reel")]

    private func call(_ name: String, _ args: [String: JSONValue] = [:], banners: StubBanners,
                      policy: PermissionPolicy = PermissionPolicy(skipPermissions: true, config: nil),
                      store: @escaping @Sendable () throws -> [StoredIPhoneNotification]) -> (text: String, isError: Bool) {
        let server = MCPServer(policy: policy, transport: .stdio)
        MirroirMCP.registerNotificationTools(server: server, policy: policy, source: banners, store: store)
        let response = server.handleRequest(JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string(name), "arguments": .object(args)])))
        guard case .object(let result)? = response?.result,
              case .array(let content)? = result["content"],
              case .object(let first)? = content.first,
              case .string(let text)? = first["text"] else { return ("", false) }
        if case .bool(let isError)? = result["isError"] { return (text, isError) }
        return (text, false)
    }

    func testOnlyTheIPhonesBannersAreListed() {
        let stored = self.stored
        let reply = call("notifications", banners: StubBanners([mail, instagram]), store: { stored })
        XCTAssertFalse(reply.isError)
        XCTAssertTrue(reply.text.contains("Instagram: alex.photo — liked your reel [id: IG-1]"), reply.text)
        XCTAssertFalse(reply.text.contains("Invoice"), reply.text)
        XCTAssertFalse(reply.text.contains("Bob"), reply.text)
        XCTAssertTrue(reply.text.contains("1 other banner is not from the iPhone"), reply.text)
    }

    func testNoIPhoneBannerSaysSo() {
        let reply = call("notifications", banners: StubBanners([mail]), store: { [] })
        XCTAssertFalse(reply.isError)
        XCTAssertTrue(reply.text.hasPrefix("No iPhone notification is showing"), reply.text)
        XCTAssertFalse(reply.text.contains("Invoice"))
    }

    func testAnUnreadableStoreListsNothing() {
        let reply = call("notifications", banners: StubBanners([mail, instagram]), store: { throw StoreUnreadable() })
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("Full Disk Access"), reply.text)
        XCTAssertFalse(reply.text.contains("liked your reel"))
        XCTAssertFalse(reply.text.contains("Invoice"))
    }

    func testNoNotificationCenterIsAnError() {
        XCTAssertTrue(call("notifications", banners: StubBanners(nil), store: { [] }).isError)
    }

    func testAnIPhoneBannerIsPressed() {
        let banners = StubBanners([mail, instagram])
        let stored = self.stored
        let reply = call("open_notification", ["id": .string("IG-1")], banners: banners, store: { stored })
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertEqual(banners.pressed, ["IG-1"])
    }

    func testABannerOfABlockedAppIsNotPressed() {
        let stored = self.stored
        let blocked = PermissionPolicy(skipPermissions: false, config: PermissionConfig(
            allow: ["open_notification"], blockedApps: ["instagram"]))
        let banners = StubBanners([instagram])
        let reply = call("open_notification", ["id": .string("IG-1")], banners: banners, policy: blocked,
                         store: { stored })
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("blocked by permissions config"), reply.text)
        XCTAssertTrue(banners.pressed.isEmpty)

        let otherApp = PermissionPolicy(skipPermissions: false, config: PermissionConfig(
            allow: ["open_notification"], blockedApps: ["Wallet"]))
        let open = StubBanners([instagram])
        XCTAssertFalse(call("open_notification", ["id": .string("IG-1")], banners: open, policy: otherApp,
                            store: { stored }).isError, "an app that is not listed still opens")
        XCTAssertEqual(open.pressed, ["IG-1"])
    }

    func testWhileDrivingOnlyABannerOfAnAllowedAppMayOpen() {
        func driving(_ apps: [String]) -> PermissionPolicy {
            PermissionPolicy(skipPermissions: true, config: nil,
                             drivingSource: { DrivingRules(on: true, allowedApps: apps) })
        }
        let refusal = IPhoneNotifications.openRefusal(instagram, policy: driving(["Spotify"]))
        XCTAssertTrue(refusal?.contains("while driving") ?? false, refusal ?? "not refused")
        XCTAssertNil(IPhoneNotifications.openRefusal(instagram, policy: driving(["Instagram"])))
    }

    func testABannerThatNamesNoAppIsNotPressedWhileAppsAreRestricted() {
        let nameless = NotificationBanner(id: "IG-1", app: "", title: "alex.photo", subtitle: "",
                                          body: "liked your reel")
        let stored = self.stored
        let blocked = PermissionPolicy(skipPermissions: false, config: PermissionConfig(
            allow: ["open_notification"], blockedApps: ["Wallet"]))
        let banners = StubBanners([nameless])
        let reply = call("open_notification", ["id": .string("IG-1")], banners: banners, policy: blocked,
                         store: { stored })
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("names no app"), reply.text)
        XCTAssertTrue(banners.pressed.isEmpty)

        let unrestricted = StubBanners([nameless])
        XCTAssertFalse(call("open_notification", ["id": .string("IG-1")], banners: unrestricted,
                            store: { stored }).isError, "with no app list there is nothing to check")
    }

    func testAMacBannerIsNeverPressed() {
        let banners = StubBanners([mail, instagram])
        let stored = self.stored
        let reply = call("open_notification", ["id": .string("MAC-1")], banners: banners, store: { stored })
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(banners.pressed.isEmpty)
        XCTAssertFalse(reply.text.contains("Invoice"))
    }

    func testAnUnreadableStorePressesNothing() {
        let banners = StubBanners([instagram])
        let reply = call("open_notification", ["id": .string("IG-1")], banners: banners,
                         store: { throw StoreUnreadable() })
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(banners.pressed.isEmpty)
    }

    func testABannerThatWentAwayIsReported() {
        let reply = call("open_notification", ["id": .string("GONE")], banners: StubBanners([instagram]),
                         store: { [] })
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("Nothing was pressed"), reply.text)
    }

    func testAPressThatDoesNotTakeIsAnError() {
        let banners = StubBanners([instagram])
        banners.pressWorks = false
        let stored = self.stored
        XCTAssertTrue(call("open_notification", ["id": .string("IG-1")], banners: banners, store: { stored }).isError)
    }
}
