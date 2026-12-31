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
// ABOUTME: Starts iPhone Mirroring in the background when an input call finds it not running, and launches apps through Spotlight.
// ABOUTME: A launch taps the app's top-hit tile (Return when there is none); a typed name that never shows is pasted, then goes to the Home Screen.

import Foundation
import HelperLib

extension InputSimulation {

    /// Launch a target that is not running, without making it active, and
    /// wait for its session to come up. Only a bridge that can launch its
    /// app (iPhone Mirroring) does anything; other targets are started by
    /// the user. Nothing is sent: the caller's connection check then reports
    /// whatever state the launch reached.
    func launchIfNotRunning(tag: String) {
        guard bridge.getState() == .notRunning,
              let launcher = bridge as? MenuActionCapable else { return }
        guard launcher.launchInBackground() else {
            DebugLog.log(tag, "target not running and the background launch was refused")
            return
        }
        DebugLog.log(tag, "target not running — launched in the background")
        waitForConnection(tag: tag)
    }

    /// Wait while the session is starting: the process launching, the window
    /// opening, or the window reading "Connecting to". Returns as soon as the
    /// session is connected, shows a block that waiting does not clear (the
    /// iPhone in use, a Connect button, a Mac prompt), or
    /// `EnvConfig.launchConnectTimeoutUs` passes.
    func waitForConnection(tag: String) {
        let pollUs = max(EnvConfig.launchConnectPollUs, 1)
        var waitedUs: UInt32 = 0
        while waitedUs < EnvConfig.launchConnectTimeoutUs {
            let state = bridge.getState()
            if state == .connected { return }
            if state == .paused,
               (bridge as? MenuActionCapable)?.sessionBlock()?.move != .waitWhileConnecting {
                return
            }
            usleep(pollUs)
            waitedUs += pollUs
        }
        DebugLog.log(tag, "session still starting after \(waitedUs / 1000)ms")
    }

    /// Launch an app by name using Spotlight search.
    /// Opens Spotlight, types the app name, waits for results, and taps the top
    /// hit's tile when it is the app (Return when the top hit is an app with no
    /// tile read). When the typed name never shows, the app is opened from its
    /// Home Screen icon instead (see `launchFromHomeScreen`).
    /// Returns nil on success, or an error message on failure.
    func launchApp(name: String) -> String? {
        if let stateError = ensureConnected(tag: "launchApp") {
            return stateError
        }
        // A name is typed whole, so a line break in it would press Return on whatever result shows by then.
        guard !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains) else {
            return "The app name holds a line break or a control character, so nothing was typed."
        }
        DebugLog.log("launchApp", "launching '\(name)'")
        switch launchThroughMacSpotlight(name: name) {
        case .launched: return nil
        case .refused(let message): return message
        case .fallBack: break
        }

        // Step 1: Open Spotlight via menu action (requires MenuActionCapable). The
        // screen before it is kept to tell when Spotlight has opened. It is read
        // settled: a frame caught mid-transition (right after press_home) must not
        // decide that Spotlight is already open, which skips the menu item.
        let beforeOpen = pasteVerifier?.describe(settleTimeoutUs: EnvConfig.frameSettleTimeoutUs)?.elements ?? []
        let openFailure = "Failed to open Spotlight. Is target '\(bridge.targetName)' running?"
        guard let menuBridge = bridge as? (any MenuActionCapable) else {
            DebugLog.log("launchApp", "ERROR: failed to open Spotlight")
            return openFailure
        }
        // The menu item toggles Spotlight: pressed while Spotlight is open, it
        // closes it, and the name would then be typed into the app behind.
        let alreadyOpen = SpotlightDetector.isSpotlightVisible(elements: beforeOpen)
        if alreadyOpen {
            DebugLog.log("launchApp", "Spotlight already open; menu item not pressed")
        } else {
            guard menuBridge.triggerMenuAction(menu: "View", item: "Spotlight") else {
                DebugLog.log("launchApp", "ERROR: failed to open Spotlight")
                return openFailure
            }
            usleep(EnvConfig.spotlightAppearanceUs)
        }

        // Step 2: Type the app name, and confirm Spotlight shows it before Return.
        // Spotlight can reopen holding the previous query in a state that swallows
        // keystrokes; Return would then launch the previous result.
        guard let opened = spotlightScreen(replacing: beforeOpen) ?? spotlightFromHome(menuBridge) else {
            return "Spotlight did not open (or the screen could not be read), so " +
                "'\(name)' was not searched for; Return was not pressed."
        }
        // An app tile a held query already shows is tapped instead: typing into a
        // held query can be ignored. The idle page holds no query and takes typing,
        // which is more reliable than its suggestion tiles.
        if let tile = SpotlightAppTile.label(for: name, in: opened.elements),
           SpotlightAppTile.isInTopHitRow(tile, in: opened.elements) {
            return openTile(tile, name: name, spotlight: opened.elements)
        }
        let before = opened.elements.map(\.text)
        // Spotlight left open keeps its query unselected, and typing would add to it.
        // Reopened, it selects the query, so typing replaces it.
        if alreadyOpen {
            _ = pressKey(keyName: "a", modifiers: ["command"])
        }
        let typeResult = typeText(name)
        guard typeResult.success else {
            DebugLog.log("launchApp", "ERROR: failed to type app name")
            // The menu item toggles it: left open, the next Return would open its result.
            _ = menuBridge.triggerMenuAction(menu: "View", item: "Spotlight")
            return typeResult.error ?? "Failed to type app name"
        }
        usleep(EnvConfig.searchResultsPopulateUs)
        guard spotlightShows(name, comparedTo: before)
                || pastedIntoSpotlight(name, comparedTo: before, field: opened.elements) else {
            // Spotlight can open on its idle page, then restore the held query that
            // swallowed the typing: its tile for this app still opens it.
            if let screen = pasteVerifier?.describe(settleTimeoutUs: 0),
               let tile = SpotlightAppTile.label(for: name, in: screen.elements) {
                return openTile(tile, name: name, spotlight: screen.elements)
            }
            DebugLog.log("launchApp", "'\(name)' never appeared in Spotlight; trying its Home Screen icon")
            guard let homeFailure = launchFromHomeScreen(name: name) else { return nil }
            return Self.spotlightIgnoredTyping(name: name, homeFailure: homeFailure)
        }

        // Step 3: Open the top result, once that result is an app. Without one,
        // Return opens a web suggestion or an App Store page.
        guard let results = appTopHitScreen(name: name) else {
            DebugLog.log("launchApp", "ERROR: no app is Spotlight's top result for '\(name)'")
            // The menu item toggles it: leave the iPhone as it was, not on this query.
            _ = menuBridge.triggerMenuAction(menu: "View", item: "Spotlight")
            return "Spotlight lists no app as its top result for '\(name)', so Return was not "
                + "pressed: pressing it would open a web suggestion or an App Store page. The app "
                + "may not be installed, or its name on this iPhone may differ."
        }
        // The app's own tile is tapped: in a session where Spotlight stops
        // taking typing (iOS 26, carnet#60), Return does nothing either.
        if let tile = SpotlightAppTile.label(for: name, in: results),
           SpotlightAppTile.isInTopHitRow(tile, in: results) {
            return openTile(tile, name: name, spotlight: results)
        }
        // Return opens the top hit, which was not matched to the name: the app it
        // is must pass the same check the name did, or a blocked app opens under
        // a partial name.
        if let policy = launchPolicy, let height = bridge.getWindowInfo()?.size.height,
           let refused = BlockedAppTapGuard.refusedTopHit(
               in: results, windowHeight: Double(height), policy: policy) {
            DebugLog.log("launchApp", "top hit '\(refused.app)' refused for '\(name)'")
            _ = menuBridge.triggerMenuAction(menu: "View", item: "Spotlight")
            return "Spotlight's top result for '\(name)' is '\(refused.app)', so Return was not pressed. "
                + refused.reason
        }
        let keyResult = pressKey(keyName: "return")
        guard keyResult.success else {
            DebugLog.log("launchApp", "ERROR: failed to press Return")
            return keyResult.error ?? "Failed to press Return"
        }
        if spotlightClosed(after: results) == nil { closeSpotlightOverFrontApp(name: name) }

        DebugLog.log("launchApp", "launched '\(name)' OK")
        return nil
    }

    /// The first screen with Spotlight gone and `spotlight` no longer showing,
    /// polling for up to `pasteVerifyTimeoutUs`; nil when Spotlight stays open.
    private func spotlightClosed(after spotlight: [TapPoint]) -> ScreenDescriber.DescribeResult? {
        pollScreen { screen in
            !SpotlightDetector.isSpotlightVisible(elements: screen.elements)
                && !StructuralFingerprint.areEquivalent(spotlight, screen.elements)
        }
    }

    /// iOS ignores opening the app already in front from Spotlight: Return and
    /// the app's tile both leave Spotlight open over it (iPhone 16, iOS 26,
    /// measured 2026-12-07; launching another app from the same screen worked).
    /// Escape closes Spotlight back to that app: the first clears the query and
    /// leaves the empty field over the app, the second closes it (measured).
    /// Whether the app is the one asked for is left to the launch confirmation,
    /// which fails on the Home Screen or a Spotlight still open. True when
    /// Spotlight closed.
    @discardableResult
    private func closeSpotlightOverFrontApp(name: String) -> Bool {
        DebugLog.log("launchApp", "Spotlight stayed open on '\(name)', the app in front: pressing Escape")
        for _ in 0 ..< Self.spotlightEscapePresses {
            guard let before = pasteVerifier?.describe(settleTimeoutUs: 0)?.elements,
                  pressKey(keyName: "escape").success,
                  let after = pollScreen(until: { !StructuralFingerprint.areEquivalent(before, $0.elements) })
            else { return false }
            if !SpotlightDetector.isSpotlightVisible(elements: after.elements) { return true }
        }
        return false
    }

    /// Escapes that close a Spotlight holding a query: one clears it, one closes it.
    static let spotlightEscapePresses = 2

    /// Every text line on screen, read once through `pasteVerifier`. Nil when
    /// there is no reader or the screen cannot be read.
    func screenLines() -> [String]? {
        guard let result = pasteVerifier?.describe(settleTimeoutUs: 0),
              result.ocrFailure == nil else { return nil }
        return result.elements.map(\.text)
    }

    /// The screen once Spotlight shows on it, polling for up to
    /// `pasteVerifyTimeoutUs`; nil when it never does or cannot be read. Spotlight
    /// shows when its known headings appear or the screen no longer matches
    /// `previous` (the headings are localized, and only some locales are known).
    private func spotlightScreen(replacing previous: [TapPoint]) -> ScreenDescriber.DescribeResult? {
        pollScreen { screen in
            SpotlightDetector.isSpotlightVisible(elements: screen.elements)
                || !StructuralFingerprint.areEquivalent(previous, screen.elements)
        }
    }

    /// Spotlight opened from the Home Screen, for when it did not open where the
    /// iPhone was; nil when it does not show there either. The menu item does
    /// nothing over some apps (Weather, every try on 2026-12-28 and 29), and Spotlight
    /// opened while a Home transition finishes is closed again by it.
    private func spotlightFromHome(_ menuBridge: any MenuActionCapable) -> ScreenDescriber.DescribeResult? {
        DebugLog.log("launchApp", "Spotlight did not open; opening it from the Home Screen")
        guard let pasteVerifier else { return nil }
        if case .failed(let reason) = MirroringMenuCommand.pressHome(
            bridge: bridge, input: self, describer: pasteVerifier) {
            DebugLog.log("launchApp", "Home not reached: \(reason)")
            return nil
        }
        guard let home = pasteVerifier.describe(settleTimeoutUs: EnvConfig.frameSettleTimeoutUs),
              home.ocrFailure == nil,
              menuBridge.triggerMenuAction(menu: "View", item: "Spotlight") else { return nil }
        return spotlightScreen(replacing: home.elements)
    }

    /// The first read of the screen `isDone` accepts, polling every
    /// `pasteVerifyPollUs` for up to `pasteVerifyTimeoutUs`; nil when none
    /// does or the screen cannot be read.
    func pollScreen(
        until isDone: (ScreenDescriber.DescribeResult) -> Bool
    ) -> ScreenDescriber.DescribeResult? {
        let poll = max(1, EnvConfig.pasteVerifyPollUs)
        let attempts = max(1, Int(EnvConfig.pasteVerifyTimeoutUs / poll))
        for attempt in 0 ..< attempts {
            if attempt > 0 { usleep(poll) }
            if let screen = pasteVerifier?.describe(settleTimeoutUs: 0),
               screen.ocrFailure == nil, isDone(screen) {
                return screen
            }
        }
        return nil
    }

    /// Tap the Spotlight tile showing `name`, then confirm Spotlight closed: its
    /// known headings are gone and the screen no longer matches `spotlight`,
    /// polling for up to `pasteVerifyTimeoutUs`. Nil on success, else why it failed.
    private func openTile(_ tile: TapPoint, name: String, spotlight: [TapPoint]) -> String? {
        DebugLog.log("launchApp", "tapping the '\(name)' tile Spotlight already shows")
        let point = SpotlightAppTile.tapPoint(for: tile)
        if let tapError = tap(x: point.x, y: point.y) {
            return "Failed to tap the '\(name)' tile in Spotlight: \(tapError)"
        }
        if spotlightClosed(after: spotlight) != nil || closeSpotlightOverFrontApp(name: name) { return nil }
        return "Tapped the '\(name)' tile in Spotlight but Spotlight is still open, so " +
            "'\(name)' did not launch."
    }

    /// The Spotlight screen once its top result is an app, polling for up to
    /// `pasteVerifyTimeoutUs`, because results fill in after the typed text
    /// shows. Two reads in a row must agree: the field can say it opens the
    /// result before the result's App Store button is drawn (XR, iOS 26,
    /// 2026-11-16: Return opened OpenTable's store page, carnet#74). Nil when
    /// no app named `name` becomes the top result.
    private func appTopHitScreen(name: String) -> [TapPoint]? {
        let poll = max(1, EnvConfig.pasteVerifyPollUs)
        let attempts = max(1, Int(EnvConfig.pasteVerifyTimeoutUs / poll))
        var previous: [TapPoint]?
        for attempt in 0 ..< attempts {
            if attempt > 0 { usleep(poll) }
            guard let screen = pasteVerifier?.describe(settleTimeoutUs: 0), screen.ocrFailure == nil,
                  SpotlightDetector.returnOpensApp(elements: screen.elements, name: name) else {
                previous = nil
                continue
            }
            if let previous, StructuralFingerprint.areEquivalent(previous, screen.elements) {
                DebugLog.log("launchApp", "top hit agreed on two reads: "
                    + screen.elements.map(\.text).joined(separator: " | "))
                return screen.elements
            }
            previous = screen.elements
        }
        return nil
    }

    /// The error when Spotlight never showed the typed `name` and its Home
    /// Screen icon did not open it either.
    static func spotlightIgnoredTyping(name: String, homeFailure: String) -> String {
        "Spotlight did not show '\(name)' after it was typed, so Return was not pressed. On iOS 26, "
            + "Spotlight in an iPhone Mirroring session can take typing only once; apps still take "
            + "typing and taps still work. Opening it from its Home Screen icon failed too: \(homeFailure). "
            + "Find the app with describe_screen (in a folder, or by swiping to the App Library) and tap it."
    }

    /// Typed keys can come out as other text: a non-Latin keyboard (Korean,
    /// carnet#33) composes them into its own script. The query is selected and
    /// `name` pasted verbatim, which no layout changes. True once Spotlight
    /// shows it. A search field the typing left as it was (its placeholder, or
    /// a query held from before, carnet#60) took no keys: nothing is pasted
    /// then, because a paste there only races Universal Clipboard, which can
    /// hand over another Mac's clipboard (seen on the XR, 2026-11-14).
    private func pastedIntoSpotlight(_ name: String, comparedTo before: [String],
                                     field opened: [TapPoint]) -> Bool {
        let height = Double(bridge.getWindowInfo()?.size.height ?? 0)
        let fieldBefore = SpotlightDetector.searchFieldQuery(elements: opened, windowHeight: height)
        guard let screen = pasteVerifier?.describe(settleTimeoutUs: 0),
              let fieldNow = SpotlightDetector.searchFieldQuery(elements: screen.elements, windowHeight: height),
              !fieldNow.isEmpty, fieldNow != fieldBefore else {
            DebugLog.log("launchApp", "typing '\(name)' left Spotlight's field as it was; not pasting")
            return false
        }
        DebugLog.log("launchApp", "typed '\(name)' came out as other text; selecting it and pasting the name")
        guard pressKey(keyName: "a", modifiers: ["command"]).success,
              pasteText(name).success else { return false }
        return spotlightShows(name, comparedTo: before)
    }

    /// Whether `name` shows up on screen more often than in `before`, polling
    /// for up to `pasteVerifyTimeoutUs`.
    private func spotlightShows(_ name: String, comparedTo before: [String]) -> Bool {
        pollScreen { screen in
            PasteNeedle.appearedAgain(name, before: before, after: screen.elements.map(\.text))
        } != nil
    }
}
