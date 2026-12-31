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
// ABOUTME: Tests BlockedAppTapGuard: a tap on a blocked app's labelled icon is refused on the Home Screen and in Spotlight.
// ABOUTME: Elements are OCR reads of an XR Home Screen page (French UI); the policy is the real PermissionPolicy.

import CoreGraphics
import XCTest
import HelperLib
@testable import mirroir_mcp

final class BlockedAppTapGuardTests: XCTestCase {

    private let height = 942.0

    private func el(_ text: String, _ x: Double, _ y: Double) -> TapPoint {
        TapPoint(text: text, tapX: x, tapY: y, confidence: 0.9)
    }

    /// The XR's Home Screen page (2026-11-16): icons above their labels, the search pill at the bottom.
    private var home: [TapPoint] {
        [el("Calendrier", 233, 184), el("Appareil photo", 357, 184),
         el("Horloge", 263, 289), el("App Store", 357, 289),
         el("Plans", 72, 394), el("Santé", 166, 394), el("Réglages", 263, 394),
         el("Q Rechercher", 215, 784)]
    }

    private func blocking(_ apps: [String]) -> PermissionPolicy {
        PermissionPolicy(skipPermissions: false, config: PermissionConfig(blockedApps: apps))
    }

    func testATapOnABlockedAppsIconIsRefused() {
        let refusal = BlockedAppTapGuard.refusal(
            at: CGPoint(x: 263, y: 345), elements: home, windowHeight: height, policy: blocking(["Réglages"]))
        XCTAssertNotNil(refusal)
        XCTAssertTrue(refusal?.contains("'Réglages' icon") == true, refusal ?? "")
    }

    func testATapOnTheLabelItselfIsRefused() {
        XCTAssertNotNil(BlockedAppTapGuard.refusal(
            at: CGPoint(x: 263, y: 394), elements: home, windowHeight: height, policy: blocking(["réglages"])))
    }

    func testANeighbouringIconIsAllowed() {
        XCTAssertNil(BlockedAppTapGuard.refusal(
            at: CGPoint(x: 166, y: 345), elements: home, windowHeight: height, policy: blocking(["Réglages"])))
        XCTAssertNil(BlockedAppTapGuard.refusal(
            at: CGPoint(x: 263, y: 240), elements: home, windowHeight: height, policy: blocking(["Réglages"])),
            "the Horloge icon sits above Réglages' reach")
    }

    /// Text that names a blocked app inside an app (a Settings link, a message) is no icon.
    func testTheSameWordOutsideTheHomeScreenIsAllowed() {
        let inApp = [el("Réglages", 263, 394), el("Général", 120, 300)]
        XCTAssertNil(BlockedAppTapGuard.refusal(
            at: CGPoint(x: 263, y: 394), elements: inApp, windowHeight: height, policy: blocking(["Réglages"])))
    }

    func testASpotlightTileOfABlockedAppIsRefused() {
        let spotlight = [el("Meilleur résultat", 86, 107), el("Réglages", 79, 219), el("Réglages - Ouvrir", 156, 874)]
        XCTAssertNotNil(BlockedAppTapGuard.refusal(
            at: CGPoint(x: 79, y: 189), elements: spotlight, windowHeight: height, policy: blocking(["Réglages"])))
    }

    // MARK: - Driving: the Dock (carnet#83)

    private func driving(_ apps: [String]) -> PermissionPolicy {
        PermissionPolicy(skipPermissions: true, config: nil,
                         drivingSource: { DrivingRules(on: true, allowedApps: apps) })
    }

    /// Parked CarPlay test, 2026-11-16: a Dock tap opened Messages, which
    /// driving mode did not list. Dock icons carry no name to check.
    func testADockTapIsRefusedWhileDriving() {
        let refusal = BlockedAppTapGuard.refusal(
            at: CGPoint(x: 341, y: 850), elements: home, windowHeight: height, policy: driving(["Spotify"]))
        XCTAssertTrue(refusal?.contains("lands in the Dock") == true, refusal ?? "nil")
    }

    /// The same page in iPhone Mirroring's small window, 212 points wide.
    func testInASmallWindowTheReachOfAnIconAndTheDockShrink() {
        let scale = BlockedAppTapGuard.iconScale(windowWidth: 212)
        let small = home.map { el($0.text, $0.tapX * scale, $0.tapY * scale) }
        func refusal(_ x: Double, _ y: Double, _ policy: PermissionPolicy) -> String? {
            BlockedAppTapGuard.refusal(at: CGPoint(x: x * scale, y: y * scale), elements: small,
                                       windowHeight: height * scale, iconScale: scale, policy: policy)
        }
        XCTAssertNotNil(refusal(263, 345, blocking(["Réglages"])))
        XCTAssertNil(refusal(166, 345, blocking(["Réglages"])), "beside it")
        XCTAssertNil(refusal(263, 240, blocking(["Réglages"])), "above it")
        XCTAssertNotNil(refusal(341, 806, driving(["Spotify"])), "the top of the Dock")
        XCTAssertNil(refusal(72, 350, driving(["Plans"])))
    }

    func testAListedAppsIconAboveTheDockStillOpensWhileDriving() {
        XCTAssertNil(BlockedAppTapGuard.refusal(
            at: CGPoint(x: 72, y: 350), elements: home, windowHeight: height, policy: driving(["Plans"])))
    }

    func testTheDockIsNotCheckedWhenNotDriving() {
        XCTAssertNil(BlockedAppTapGuard.refusal(
            at: CGPoint(x: 341, y: 850), elements: home, windowHeight: height, policy: blocking(["Réglages"])))
    }

    func testNothingIsBlockedWithoutBlockedApps() {
        XCTAssertNil(BlockedAppTapGuard.refusal(
            at: CGPoint(x: 263, y: 345), elements: home, windowHeight: height,
            policy: PermissionPolicy(skipPermissions: false, config: nil)))
    }

    // MARK: - Return on a Spotlight top hit

    /// "Wal" typed in Spotlight (XR layout): the top hit is Wallet.
    private var spotlightHoldingWal: [TapPoint] {
        [el("Meilleur résultat", 86, 107), el(CoreMLElementDetector.iconLabel, 81, 177),
         el("Wallet", 79, 219), el("Q Wal", 107, 872)]
    }

    private func describer(_ elements: [TapPoint]) -> StubDescriber {
        let stub = StubDescriber()
        stub.describeResult = ScreenDescriber.DescribeResult(elements: elements, screenshotBase64: "img")
        return stub
    }

    private func bridge(_ windowHeight: Double) -> StubBridge {
        let stub = StubBridge()
        stub.windowInfo = WindowInfo(windowID: 1, position: .zero,
                                     size: CGSize(width: 269, height: windowHeight), pid: 1)
        return stub
    }

    /// "Wallet" typed in Spotlight on a French iPhone 16, iOS 27 (2026-12-05,
    /// a 269x595 window): the field completes the query with the app's French
    /// name, and the Portefeuille tile shows under no heading. Return opened Wallet.
    private var spotlightHoldingWalletInFrench: [TapPoint] {
        [el("Wallet - Portefeuille", 99, 77), el("Autres", 220, 159),
         el(CoreMLElementDetector.iconLabel, 53, 162), el("Portefeuille", 53, 184),
         el("Mail", 40, 209), el("Rechercher dans l'app •", 187, 210),
         el("Sépaq", 86, 234), el("Vos billets électroniques - Sépaq -...", 150, 248),
         el("Photos des apps", 69, 437), el("En afficher plus ›", 203, 438),
         el("Réglages", 51, 521), el("Rechercher dans l'app •", 187, 522),
         el("Portefeuille et Apple Pay", 133, 557)]
    }

    func testReturnIsRefusedUnderTheNameTypedWhenTheTileShowsTheAppsLocalName() {
        let refusal = BlockedAppTapGuard.returnRefusal(
            pressesReturn: true, bridge: bridge(595), describer: describer(spotlightHoldingWalletInFrench),
            policy: blocking(["Wallet"]))
        XCTAssertTrue(refusal?.contains("'Wallet'") == true, refusal ?? "nil")
    }

    func testReturnIsRefusedUnderTheLocalNameWithNoHeading() {
        let refusal = BlockedAppTapGuard.returnRefusal(
            pressesReturn: true, bridge: bridge(595), describer: describer(spotlightHoldingWalletInFrench),
            policy: blocking(["Portefeuille"]))
        XCTAssertTrue(refusal?.contains("'Portefeuille'") == true, refusal ?? "nil")
    }

    func testAnAllowedAppUnderNoHeadingStillOpens() {
        XCTAssertNil(BlockedAppTapGuard.returnRefusal(
            pressesReturn: true, bridge: bridge(595), describer: describer(spotlightHoldingWalletInFrench),
            policy: blocking(["Banking"])))
    }

    /// A result title further down with a dash in it is no completion.
    func testOnlyTheSearchFieldsCompletionIsRead() {
        XCTAssertEqual(
            BlockedAppTapGuard.returnCandidates(in: spotlightHoldingWalletInFrench, windowHeight: 595),
            ["Wallet", "Portefeuille", "Portefeuille"])
    }

    func testACompletionSplitsOnItsSpacedDashOnly() {
        XCTAssertEqual(SpotlightDetector.completionNames("Q Horloge - Ouvrir"), ["Horloge"])
        XCTAssertEqual(SpotlightDetector.completionNames("Wallet — Portefeuille"), ["Wallet", "Portefeuille"])
        XCTAssertEqual(SpotlightDetector.completionNames("Coca-Cola - Ouvrir"), ["Coca-Cola"])
        XCTAssertNil(SpotlightDetector.completionNames("Coca-Cola"))
        XCTAssertNil(SpotlightDetector.completionNames("Portefeuille"))
    }

    func testATapOnTheTileUnderNoHeadingIsRefused() {
        XCTAssertNotNil(BlockedAppTapGuard.refusal(
            at: CGPoint(x: 53, y: 165), elements: spotlightHoldingWalletInFrench, windowHeight: 595,
            policy: blocking(["Portefeuille"])))
    }

    func testReturnOnABlockedTopHitIsRefused() {
        let refusal = BlockedAppTapGuard.returnRefusal(
            pressesReturn: true, bridge: bridge(height), describer: describer(spotlightHoldingWal), policy: blocking(["Wallet"]))
        XCTAssertTrue(refusal?.contains("'Wallet'") == true, refusal ?? "nil")
    }

    func testReturnOnAnAllowedTopHitIsNotRefused() {
        XCTAssertNil(BlockedAppTapGuard.returnRefusal(
            pressesReturn: true, bridge: bridge(height), describer: describer(spotlightHoldingWal), policy: blocking(["Banking"])))
    }

    func testOtherKeysAndReturnOutsideSpotlightAreNotChecked() {
        let policy = blocking(["Wallet"])
        XCTAssertNil(BlockedAppTapGuard.returnRefusal(
            pressesReturn: false, bridge: bridge(height), describer: describer(spotlightHoldingWal), policy: policy))
        XCTAssertNil(BlockedAppTapGuard.returnRefusal(
            pressesReturn: true, bridge: bridge(height), describer: describer(home), policy: policy))
    }

    /// A screen that cannot be read cannot clear a tap: with blockedApps set,
    /// it is refused and nothing is sent (GitHub #103: a read that times out).
    func testAnUnreadableScreenRefusesATapWhenAppsAreBlocked() {
        let failing = StubDescriber()
        failing.describeResult = ScreenDescriber.DescribeResult(
            elements: [], screenshotBase64: "img",
            ocrFailure: "Vision text recognition did not answer: the accurate read took longer than 15 s")
        let refusal = BlockedAppTapGuard.refusal(
            target: .point(CGPoint(x: 263, y: 345)), bridge: bridge(height), describer: failing,
            policy: blocking(["Réglages"]))
        XCTAssertTrue(refusal?.contains("could not be read (Vision text recognition did not answer") == true,
                      refusal ?? "")
        XCTAssertTrue(refusal?.contains("No input was sent") == true)

        let noFrame = StubDescriber()
        XCTAssertTrue(BlockedAppTapGuard.refusal(
            target: .point(CGPoint(x: 263, y: 345)), bridge: bridge(height), describer: noFrame,
            policy: blocking(["Réglages"]))?.contains("no frame was captured") == true)
    }

    /// The fast fallback read "alendrier" for "Calendrier" on this Home Screen
    /// (2026-12-07): a blocked app's label may not be readable, so it clears nothing.
    func testAFastFallbackReadRefusesATapWhenAppsAreBlocked() {
        let stub = describer(home)
        var fallback = ScreenDescriber.DescribeResult(elements: home, screenshotBase64: "img")
        fallback.textReading = VisionReadReport.Reading(
            number: 1, level: .fast, fallback: "an earlier accurate read has been running for 20 s")
        stub.describeResult = fallback
        let refusal = BlockedAppTapGuard.refusal(
            target: .point(CGPoint(x: 72, y: 345)), bridge: bridge(height), describer: stub,
            policy: blocking(["Réglages"]))
        XCTAssertTrue(refusal?.contains("read only at the fast level") == true, refusal ?? "")
    }

    func testAnUnreadableScreenIsNotReadWithoutBlockedApps() {
        let failing = StubDescriber()
        XCTAssertNil(BlockedAppTapGuard.refusal(
            target: .point(CGPoint(x: 263, y: 345)), bridge: bridge(height), describer: failing,
            policy: PermissionPolicy(skipPermissions: false, config: nil)))
        XCTAssertEqual(failing.describeCallCount, 0)
    }

    func testReturnReadsNoScreenWithoutBlockedApps() {
        let stub = describer(spotlightHoldingWal)
        XCTAssertNil(BlockedAppTapGuard.returnRefusal(
            pressesReturn: true, bridge: bridge(height), describer: stub,
            policy: PermissionPolicy(skipPermissions: false, config: nil)))
        XCTAssertEqual(stub.describeCallCount, 0)
    }

    func testEveryWayOfPressingReturnIsRecognized() {
        for key in ["return", "\n", "\r"] {
            XCTAssertTrue(BlockedAppTapGuard.pressesReturn(key: key), key.debugDescription)
        }
        for key in ["tab", "a", "escape", "returns"] {
            XCTAssertFalse(BlockedAppTapGuard.pressesReturn(key: key), key)
        }
        XCTAssertTrue(BlockedAppTapGuard.typesReturn("Wallet\n"))
        XCTAssertTrue(BlockedAppTapGuard.typesReturn("Wal\rlet"))
        XCTAssertFalse(BlockedAppTapGuard.typesReturn("Wallet"))
    }
}
