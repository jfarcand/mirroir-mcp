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
// ABOUTME: End-to-end notifications against FakeMirroring: it shows banners shaped like Notification Center's,
// ABOUTME: the tools read them through Accessibility, list only the one the store holds, and press it open.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class NotificationIntegrationTests: XCTestCase {

    private var bridge: MirroringBridge!
    private var store: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try IntegrationTestHelper.ensureFakeMirroringRunning()
        bridge = MirroringBridge(bundleID: IntegrationTestHelper.fakeBundleID)
        guard IntegrationTestHelper.ensureWindowReady(bridge: bridge) else {
            throw IntegrationTestError.windowNotCapturable
        }
        IntegrationTestHelper.resetScenario(bridge: bridge)
        store = FileManager.default.temporaryDirectory.appendingPathComponent("store-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: store)
        // Leave no banner up and FakeMirroring back on Settings, where the next suites start.
        let source = LiveNotificationBannerSource(bundleID: IntegrationTestHelper.fakeBundleID)
        for banner in source.banners() ?? [] { _ = source.press(id: banner.id) }
        if let bridge {
            IntegrationTestHelper.resetScenario(bridge: bridge)
            usleep(500_000)
            IntegrationTestHelper.ensureWindowReady(bridge: bridge)
        }
        super.tearDown()
    }

    /// Ask FakeMirroring for a banner, as the iPhone's push makes macOS show one.
    /// `style` is `banner` for a Banners-style app, `alert` for an Alerts-style one.
    private func post(app: String, title: String, body: String, id: String, style: String) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.jfarcand.FakeMirroring.notify"), object: nil,
            userInfo: ["app": app, "title": title, "body": body, "id": id, "style": style, "seconds": "30"],
            deliverImmediately: true)
    }

    /// Put one delivered notification in the stand-in store, as the iPhone's would be.
    private func storeIPhoneNotification(sender: String, message: String) throws {
        let folder = store.appendingPathComponent("APP")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let archive = try NSKeyedArchiver.archivedData(
            withRootObject: [["CommunicationContextSender": sender, "AppNotificationMessage": message] as NSDictionary]
                as NSArray, requiringSecureCoding: false)
        try archive.write(to: folder.appendingPathComponent(IPhoneNotificationStore.fileName))
    }

    private func waitFor(_ id: String, in source: LiveNotificationBannerSource, present: Bool) -> Bool {
        for _ in 0 ..< 30 {
            if (source.banners()?.contains { $0.id == id } ?? false) == present { return true }
            usleep(100_000)
        }
        return false
    }

    private func call(_ server: MCPServer, _ name: String, _ args: [String: JSONValue] = [:]) -> (text: String, isError: Bool) {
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

    func testTheIPhonesBannerIsListedAndOpensTheApp() throws {
        let source = LiveNotificationBannerSource(bundleID: IntegrationTestHelper.fakeBundleID)
        let iPhoneID = UUID().uuidString
        let macID = UUID().uuidString
        try storeIPhoneNotification(sender: "alex.photo", message: "liked your reel")
        // One of each style: Notification Center gives them different subroles.
        post(app: "Mail", title: "Bob", body: "Invoice attached", id: macID, style: "alert")
        post(app: "Instagram", title: "alex.photo", body: "liked your reel", id: iPhoneID, style: "banner")
        XCTAssertTrue(waitFor(iPhoneID, in: source, present: true), "the banner never showed")
        XCTAssertTrue(waitFor(macID, in: source, present: true), "the second banner never showed")

        let root = store!
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        MirroirMCP.registerNotificationTools(server: server, policy: policy, source: source, store: {
            try IPhoneNotificationStore.delivered(under: root)
        })

        let listed = call(server, "notifications")
        XCTAssertFalse(listed.isError, listed.text)
        XCTAssertTrue(listed.text.contains("Instagram: alex.photo — liked your reel [id: \(iPhoneID)]"), listed.text)
        XCTAssertFalse(listed.text.contains("Invoice"), listed.text)

        XCTAssertTrue(call(server, "open_notification", ["id": .string(macID)]).isError)
        XCTAssertTrue(waitFor(macID, in: source, present: true), "the Mac's banner was pressed")

        let opened = call(server, "open_notification", ["id": .string(iPhoneID)])
        XCTAssertFalse(opened.isError, opened.text)
        XCTAssertTrue(waitFor(iPhoneID, in: source, present: false), "the pressed banner stayed")
        let screen = ScreenDescriber(bridge: bridge, capture: ScreenCapture(bridge: bridge))
        let texts = screen.describe(settleTimeoutUs: 500_000)?.elements.map(\.text) ?? []
        XCTAssertTrue(texts.contains { $0.contains("@johndoe") }, "Instagram did not open: \(texts)")
    }
}
