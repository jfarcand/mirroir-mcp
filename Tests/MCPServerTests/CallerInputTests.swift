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
// ABOUTME: What an app kept out of some iPhone apps can still touch, on the Home Screen, in Spotlight and inside an app.
// ABOUTME: Screens are OCR reads of an iPhone XR with a French UI; the owner's own input is never read or refused.

import CoreGraphics
import HelperLib
import XCTest
@testable import mirroir_mcp

final class CallerInputTests: XCTestCase {

    private var inner: StubInput!
    private var describer: StubDescriber!
    private var bridge: StubBridge!
    private var input: CallerInput!
    private var front: FrontApp!

    override func setUp() {
        super.setUp()
        inner = StubInput()
        describer = StubDescriber()
        bridge = StubBridge()
        bridge.windowInfo = WindowInfo(windowID: 1, position: .zero, size: CGSize(width: 430, height: 942), pid: 1)
        front = FrontApp()
        input = CallerInput(wrapping: inner, bridge: bridge, describer: describer, front: front)
    }

    private func el(_ text: String, _ x: Double, _ y: Double) -> TapPoint {
        TapPoint(text: text, tapX: x, tapY: y, confidence: 0.9)
    }

    private func show(_ elements: [TapPoint], failure: String? = nil) {
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: elements, screenshotBase64: "", ocrFailure: failure)
    }

    private var home: [TapPoint] {
        [el("Calendrier", 233, 184), el("Appareil photo", 357, 184), el("Horloge", 263, 289),
         el("App Store", 357, 289), el("Plans", 72, 394), el("Santé", 166, 394), el("Réglages", 263, 394),
         el("Q Rechercher", 215, 784)]
    }
    private var page: [TapPoint] { [el("Général", 120, 300), el("App Store", 200, 520), el("Suivant", 300, 700)] }
    private var spotlight: [TapPoint] {
        [el("Meilleur résultat", 86, 107), el("Plans", 79, 219), el("Plans - Ouvrir", 156, 874)]
    }

    private func limited<T>(_ rules: CallerRules = .chosen, _ body: () -> T) -> T {
        CallerScope.$rules.withValue({ rules }, operation: body)
    }

    private func tap(_ x: Double, _ y: Double, _ rules: CallerRules = .chosen) -> String? {
        limited(rules) { input.tap(x: x, y: y, cursorMode: nil) }
    }

    func testTheOwnerAndAnAppWithEverythingAreNeitherReadNorRefused() {
        show(home)
        XCTAssertNil(input.tap(x: 357, y: 240, cursorMode: nil))
        XCTAssertNil(tap(357, 240, .everything))
        XCTAssertEqual(inner.tapCalls.count, 2)
        XCTAssertEqual(describer.describeCallCount, 0)
    }

    func testOnTheHomeScreenOnlyAnIconThatMayOpenIsPressed() {
        show(home)
        XCTAssertNil(tap(72, 345))
        XCTAssertTrue(tap(357, 240)?.contains("App Store") == true)
        XCTAssertNotNil(tap(380, 600), "no name under the point")
        XCTAssertNotNil(tap(215, 784), "the search button opens Spotlight")
        XCTAssertNotNil(tap(72, 860), "a Dock icon has no name")
        let only = CallerRules(level: .chosen, otherApps: false, apps: [.init("Santé", opens: true)])
        XCTAssertNil(tap(166, 345, only))
        XCTAssertNotNil(tap(72, 345, only))
        XCTAssertEqual(inner.tapCalls.count, 2, "a refused tap sends nothing")
    }

    func testTheHomeScreenIsNeitherMovedNorHeld() {
        show(home)
        limited {
            XCTAssertNotNil(input.swipe(fromX: 300, fromY: 500, toX: 50, toY: 500, durationMs: 100, cursorMode: nil))
            XCTAssertNotNil(input.drag(fromX: 200, fromY: 300, toX: 200, toY: 600, durationMs: 900, cursorMode: nil))
            XCTAssertNotNil(input.longPress(x: 72, y: 345, durationMs: 800, cursorMode: nil))
            guard case .failure = input.touch(.begin(x: 72, y: 345)) else { return XCTFail("a touch began on Home") }
        }
        XCTAssertTrue(inner.swipeCalls.isEmpty)
    }

    func testInsideAnAppInputIsFreeExceptOnAClosedAppsName() {
        show(page)
        XCTAssertNil(tap(300, 700))
        XCTAssertNotNil(tap(200, 500), "an App Store icon in a folder")
        limited {
            XCTAssertNil(input.swipe(fromX: 200, fromY: 700, toX: 200, toY: 300, durationMs: 100, cursorMode: nil))
        }
    }

    func testADragFromTheScreensEdgeIsRefusedWithoutAReadAndATapThereIsNot() {
        show(page)
        limited {
            for y in [2.0, 930.0] {
                XCTAssertNotNil(input.drag(fromX: 200, fromY: y, toX: 200, toY: 500, durationMs: 900, cursorMode: nil))
            }
            XCTAssertEqual(describer.describeCallCount, 0)
            XCTAssertNil(input.tap(x: 100, y: 925, cursorMode: nil), "a tab bar reaches down there")
        }
    }

    func testAScreenThatCannotBeReadRefusesInput() {
        XCTAssertNotNil(tap(300, 700), "no frame")
        show([], failure: "timed out")
        XCTAssertNotNil(tap(300, 700))
        show(page)
        bridge.windowInfo = nil
        XCTAssertNotNil(tap(300, 700), "no window")
        XCTAssertTrue(inner.tapCalls.isEmpty)
    }

    func testReturnAndTapsAreRefusedInSpotlight() {
        show(spotlight)
        XCTAssertNotNil(tap(79, 190))
        limited {
            XCTAssertFalse(input.pressKey(keyName: "return", modifiers: []).success)
            XCTAssertFalse(input.typeText("Plans\n").success)
            XCTAssertTrue(input.typeText("Plans").success)
        }
        show(page)
        limited { XCTAssertTrue(input.pressKey(keyName: "return", modifiers: []).success) }
    }

    func testTheShortcutsThatShowEveryAppAreRefused() {
        show(page)
        limited {
            XCTAssertFalse(input.pressKey(keyName: "space", modifiers: ["command"]).success)
            XCTAssertFalse(input.pressKey(keyName: "tab", modifiers: ["Command"]).success)
            XCTAssertTrue(input.pressKey(keyName: "a", modifiers: ["command"]).success)
            XCTAssertTrue(input.pressKey(keyName: "space", modifiers: []).success)
        }
        XCTAssertTrue(input.pressKey(keyName: "space", modifiers: ["command"]).success, "the owner's own")
    }

    func testOnlyShortcutsThatEditOrGoHomeAreSentWithCommand() {
        show(page)
        limited {
            for key in ["2", "3", "4", "$", ",", "h", "q", "w", "m", "escape"] {
                XCTAssertFalse(input.pressKey(keyName: key, modifiers: ["command"]).success, key)
            }
            for key in ["1", "a", "c", "x", "z", "l", "left", "right", "up", "down", "delete"] {
                XCTAssertTrue(input.pressKey(keyName: key, modifiers: ["command"]).success, key)
            }
        }
        XCTAssertEqual(MirroringShortcutKeys.pressKeyTools(key: "4", modifiers: ["command"]), ["set_network"])
    }

    func testPastingNeedsTheSwitchForCopiedText() {
        show(page)
        var rules = CallerRules(level: .chosen, installApps: true, changeSettings: true)
        limited(rules) { XCTAssertFalse(input.pressKey(keyName: "v", modifiers: ["command"]).success) }
        limited(rules) { XCTAssertTrue(input.pressKey(keyName: "v", modifiers: []).success) }
        rules.readCopiedText = true
        limited(rules) { XCTAssertTrue(input.pressKey(keyName: "v", modifiers: ["command"]).success) }
        limited(.everything) { XCTAssertTrue(input.pressKey(keyName: "v", modifiers: ["command"]).success) }
    }

    func testTheHomeScreenIsKnownByItsIconsWithItsSearchButtonOff() {
        show(home.dropLast())
        XCTAssertNotNil(tap(380, 600), "no name under the point")
        XCTAssertNotNil(tap(263, 345), "Settings has a switch of its own")
        XCTAssertNil(tap(72, 345))
        show(page)
        XCTAssertNil(tap(380, 600), "a page of an app is not the icon grid")
    }

    /// The left columns of an iPhone 16's Home Screen in iPhone Mirroring's small window (212x471, 2026-12-29).
    func testInASmallWindowOnlyTheIconTappedCounts() {
        let screen = CallerInput.Screen(elements: [
            el("Rappels", 38, 264), el("Bourse", 83, 263), el("Lun", 68, 291), el("Photos", 38, 313), el("Notes", 83, 313),
            el("CAP", 35, 331), el("Nord", 78, 338), el("Maison", 38, 362), el("Boussole", 83, 362),
            el("Q Rechercher", 106, 386), el("CAP", 39, 420)], windowSize: CGSize(width: 212, height: 471), front: .left)
        let grid = [el("Rappels", 35, 264), el("Bourse", 82, 263), el("Horloge", 130, 264), el("Photos", 35, 313), el("Notes", 82, 313)]
        XCTAssertTrue(HomeScreenLayout.showsIconGrid(grid, windowWidth: 212), "rows 49 points apart")
        func refusal(_ x: Double, _ y: Double, _ rules: CallerRules) -> String? {
            CallerInput.refusal(true, at: CGPoint(x: x, y: y), screen: screen, rules: rules)
        }
        let only = CallerRules(level: .chosen, otherApps: false, apps: [.init("Photos", opens: true), .init("Maison", opens: true)])
        for (x, y) in [(38.0, 313.0), (38, 288), (38, 362), (35, 331)] { XCTAssertNil(refusal(x, y, only), "\(x), \(y)") }
        for (x, y) in [(83.0, 313.0), (83, 288), (38, 264), (38, 240), (83, 338)] { XCTAssertNotNil(refusal(x, y, only), "\(x), \(y)") }
        let closed = CallerRules(level: .chosen, apps: [.init("Maison", opens: false)])
        XCTAssertNotNil(refusal(35, 331, closed), "the text drawn on a closed app's icon")
        XCTAssertNil(refusal(38, 313, closed), "the icon above it")
    }

    /// Measured on an iPhone 16 in French with a video floating over its icons: the magnifier read as "Q,".
    func testTheSearchButtonIsRefusedHoweverItsMagnifierReads() {
        for label in ["Q, Rechercher", "Q Rechercher", "Q. Rechercher", "O Rechercher", "Rechercher", "QRechercher"] {
            show([el("Notes", 68, 120), el("Wallet", 166, 120), el(label, 215, 784)])
            front.leave()
            XCTAssertNotNil(tap(215, 784), label)
            show([el("Notes", 68, 120), el(label, 215, 784)])
            XCTAssertNil(tap(68, 90), "Notes may open: \(label)")
        }
    }

    func testAfterHomeTheScreenIsReadSettledAndCountsAsTheHomeScreen() {
        show(page)
        limited { XCTAssertTrue(input.pressKey(keyName: "1", modifiers: ["command"]).success) }
        XCTAssertNotNil(tap(380, 600), "the frame of the app being left is not that app")
        XCTAssertEqual(describer.lastSettleTimeoutUs, EnvConfig.frameSettleTimeoutUs)
        XCTAssertEqual(front.state, .left)
        XCTAssertNil(tap(300, 700), "a named icon")
        XCTAssertNil(tap(380, 600), "the settled screen is the app it opened")
        XCTAssertEqual(front.state, .unknown)
    }

    func testOpeningAnAppByNameComesBackToAnApp() {
        show(page)
        front.leave()
        limited { XCTAssertNil(input.launchApp(name: "Plans")) }
        XCTAssertNil(tap(380, 600))
    }

    func testTheWordSettingsIsClosedUntilAnAppIsOpenedByName() {
        show([el("Réglages", 200, 520), el("App Store", 200, 700)])
        XCTAssertTrue(tap(200, 500)?.contains("launch_app") == true, "it may be the icon in a folder")
        limited { XCTAssertNil(input.launchApp(name: "Plans")) }
        XCTAssertNil(tap(200, 500), "the app's own Settings button")
        XCTAssertNotNil(tap(200, 680))
    }

    func testAKeypadIsNotTheIconGrid() {
        let keys = [[72.0, 166, 263, 357], [72, 166, 263, 357]].enumerated().flatMap { row, xs in
            xs.map { el("\(row)", $0, 400 + Double(row) * 95) }
        }
        XCTAssertFalse(HomeScreenLayout.showsIconGrid(keys, windowWidth: 430))
        XCTAssertTrue(HomeScreenLayout.showsIconGrid(home, windowWidth: 430))
    }

    func testControlCenterTakesNoInput() {
        show([el("Mode Avion", 120, 300), el("Non", 120, 320), el("Wi-Fi", 120, 400), el("Données cellulaires", 120, 500)])
        XCTAssertNotNil(tap(120, 400))
    }

    func testNothingReadAfterHomeRefusesInput() {
        front.leave()
        show([])
        XCTAssertNotNil(tap(72, 345))
    }

    func testSpotlightIsKnownByItsSearchFieldAlone() {
        show([el("Plans", 79, 219), el("Q Plans - Ouvrir", 156, 874)])
        XCTAssertNotNil(tap(79, 190))
        limited { XCTAssertFalse(input.pressKey(keyName: "return", modifiers: []).success) }
    }

    func testAChangeOfTheRulesStopsACallUnderWay() {
        show(page)
        for rules in [CallerRules.lookOnly, .removed] {
            limited(rules) {
                XCTAssertNotNil(input.tap(x: 300, y: 700, cursorMode: nil))
                XCTAssertNotNil(input.swipe(fromX: 200, fromY: 700, toX: 200, toY: 300, durationMs: 100, cursorMode: nil))
                XCTAssertFalse(input.typeText("a").success)
                XCTAssertFalse(input.pressKey(keyName: "a", modifiers: []).success)
                XCTAssertFalse(input.shake().success)
                XCTAssertNotNil(input.launchApp(name: "Plans"))
                XCTAssertNotNil(input.openURL("https://example.com"))
                CallerInput.$ownProcedure.withValue(.changeSettings) {
                    XCTAssertNotNil(input.tap(x: 300, y: 700, cursorMode: nil))
                }
                if case .failure(.rejected) = input.touch(.end) { XCTFail("a held finger stays down") }
            }
        }
        XCTAssertTrue(inner.tapCalls.isEmpty)
        XCTAssertTrue(inner.swipeCalls.isEmpty)
    }

    func testAProcedureNeedsWhatItsToolNeedsAndNotTapAndType() {
        show(page)
        var rules = CallerRules(level: .chosen, tapAndType: false, changeSettings: true)
        limited(rules) {
            CallerInput.$ownProcedure.withValue(.changeSettings) {
                XCTAssertTrue(input.pressKey(keyName: "4", modifiers: ["command"]).success, "set_network opens Control Center")
                XCTAssertNil(input.tap(x: 100, y: 300, cursorMode: nil))
            }
            CallerInput.$ownProcedure.withValue(.readCopiedText) {
                XCTAssertFalse(input.pressKey(keyName: "c", modifiers: ["command"]).success)
            }
            XCTAssertNotNil(input.tap(x: 100, y: 300, cursorMode: nil), "no procedure of mirroir's")
        }
        rules.readCopiedText = true
        limited(rules) {
            CallerInput.$ownProcedure.withValue(.readCopiedText) {
                XCTAssertTrue(input.pressKey(keyName: "c", modifiers: ["command"]).success)
            }
        }
    }

    func testAHeldTouchStopsMovingAndAHeldPasteIsRefused() {
        limited(.lookOnly) {
            guard case .failure(.rejected) = input.touch(.move(x: 10, y: 10, durationMs: 10)) else { return XCTFail("moved") }
        }
        let rules = CallerRules(level: .chosen, installApps: true, changeSettings: true)
        XCTAssertFalse(rules.limitsApps)
        limited(rules) {
            XCTAssertTrue(input.holdKeys(HeldKeysRequest(keys: ["command", "v"].compactMap(HeldKey.resolve), durationMs: 100, drag: nil))?
                .contains("copied") == true)
        }
    }

    func testAHeldFingerIsAlwaysLifted() {
        limited {
            for command in [TouchCommand.end, .cancel] {
                if case .failure(.rejected) = input.touch(command) { XCTFail("\(command) was refused") }
            }
        }
        XCTAssertEqual(describer.describeCallCount, 0)
    }

    func testMirroirsOwnProcedureMovesThroughClosedScreens() {
        show(home)
        limited {
            CallerInput.$ownProcedure.withValue(.tapAndType) {
                XCTAssertNil(input.drag(fromX: 200, fromY: 930, toX: 200, toY: 100, durationMs: 300, cursorMode: nil))
            }
        }
    }
}
