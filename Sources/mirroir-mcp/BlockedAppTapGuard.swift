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
// ABOUTME: Refuses a tap that lands on the icon of an app blockedApps names, on the Home Screen or a Spotlight tile.
// ABOUTME: launch_app checks blockedApps by name; this closes tapping the app's icon, or Return on its Spotlight top hit.

import CoreGraphics
import Foundation
import HelperLib

/// Checks a tap point against the app icons a screen shows. An icon on a
/// Home Screen page or a Spotlight tile has its name label right below it;
/// a point inside that icon, or on the label, opens the app. When the app is
/// in `blockedApps`, the tap is refused before any input is sent.
///
/// Only labelled icons can be read: Dock icons, folders, the App Library and
/// App Switcher cards carry no name under them, so a tap there is not checked
/// against `blockedApps`. While driving, a tap in the Dock is refused outright,
/// since only listed apps may open and a Dock icon cannot be named.
enum BlockedAppTapGuard {

    /// Widest horizontal offset, in points, between a tap and the center of the
    /// label under the icon it lands on (icons are about 64pt wide).
    static let iconHalfWidth = 40.0

    /// How far above its label's center an icon reaches, in points.
    static let iconReach = 90.0

    /// How far below its label's center a tap still lands on the label.
    static let labelSlack = 15.0

    /// How far below the search pill's center the Dock begins, in points:
    /// past the pill's own lower half (XR: pill at 784, Dock icons from 812).
    static let dockGapBelowPill = 20.0

    /// The width of the window the distances of an icon are given for (an iPhone XR's, at full size).
    static let measuredWidth = 430.0

    /// The least distance between the names of two rows of icons, in points (105 on that window). A text
    /// nearer to the name below it is drawn on that name's icon.
    static let rowGap = 84.0

    /// The size of the icons in a window `width` points wide, over the measured one: iPhone Mirroring's
    /// window can be half the size, and its icons then sit closer than one icon's full-size reach.
    static func iconScale(windowWidth width: Double) -> Double { width / measuredWidth }

    /// The texts of `elements` that name an icon, without those drawn on one ("GARMIN" above "Connect").
    static func iconNames(in elements: [TapPoint], scale: Double) -> [TapPoint] {
        elements.sorted { $0.tapY > $1.tapY }.reduce(into: []) { names, text in
            let isArtwork = names.contains {
                abs($0.tapX - text.tapX) <= iconHalfWidth * scale && $0.tapY - text.tapY < rowGap * scale
                    && $0.tapY > text.tapY
            }
            if !isArtwork { names.append(text) }
        }
    }

    /// The refusal for a tap at `point` on the screen `elements` show, or nil
    /// when it lands on no labelled icon of a blocked app. Only the Home
    /// Screen and Spotlight show app icons with their names.
    static func refusal(
        at point: CGPoint, elements: [TapPoint], windowHeight: Double, iconScale: Double = 1,
        policy: PermissionPolicy
    ) -> String? {
        let home = SpotlightDetector.isHomeScreenVisible(elements: elements, windowHeight: windowHeight)
        guard home || SpotlightDetector.isSpotlightVisible(elements: elements) else { return nil }
        if home, policy.driving != nil, let pill = SpotlightDetector.homeSearchPill(in: elements, windowHeight: windowHeight),
           Double(point.y) > pill.tapY + dockGapBelowPill * iconScale {
            return "The tap at (\(Int(point.x)), \(Int(point.y))) lands in the Dock, whose icons carry no "
                + "name, so the app it opens cannot be checked against driving mode's allowed apps. "
                + "Open a listed app with launch_app. No input was sent."
        }
        for label in elements where label.text != CoreMLElementDetector.iconLabel && isOnIcon(point, of: label, scale: iconScale) {
            if case .denied(let reason) = policy.checkAppLaunch(label.text.trimmingCharacters(in: .whitespaces)) {
                return "The tap at (\(Int(point.x)), \(Int(point.y))) lands on the '\(label.text)' icon. \(reason)"
            }
        }
        return nil
    }

    /// The refusal for a tap at `point` on `ctx`'s screen right now. Reads the
    /// screen only when `policy` can refuse an app, and refuses when it cannot.
    static func refusal(at point: CGPoint, ctx: TargetContext, policy: PermissionPolicy) -> String? {
        refusal(target: .point(point), bridge: ctx.bridge, describer: ctx.ocrDescriber, policy: policy)
    }

    /// What a tap aims at: a point, or the screen text a step names.
    enum Target {
        case point(CGPoint)
        case label(String)
    }

    /// The refusal for a tap at `target` on the screen `describer` reads now.
    /// A label is found the way a tap step finds it (`ElementMatcher`). Reads
    /// the screen only when `policy` can refuse an app or an element, once for
    /// both checks. A screen that cannot be read is refused: the tap could open
    /// a blocked app or press a listed element, and a read that
    /// times out is no proof it would not. Nil when there is no window to
    /// tap, or a label is not on the screen.
    static func refusal(
        target: Target, bridge: any WindowBridging, describer: any ScreenDescribing,
        policy: PermissionPolicy
    ) -> String? {
        let skipped = SkippedElementGuard.patterns(policy)
        guard policy.ownerRestrictsApps || !skipped.isEmpty, let window = bridge.getWindowInfo()?.size else { return nil }
        guard let screen = describer.describe() else { return unreadableRefusal(reason: "no frame was captured") }
        if let reason = screen.unfitForSafetyCheck { return unreadableRefusal(reason: reason) }
        let point: CGPoint
        switch target {
        case .point(let given): point = given
        case .label(let text):
            if let given = TapStepPoint.parse(text) {
                point = CGPoint(x: given.x, y: given.y)
            } else if let match = ElementMatcher.findMatch(label: text, in: screen.elements) {
                point = CGPoint(x: match.element.tapX, y: match.element.tapY)
            } else {
                return nil
            }
        }
        return refusal(at: point, elements: screen.elements, windowHeight: Double(window.height),
                       iconScale: iconScale(windowWidth: Double(window.width)), policy: policy)
            ?? SkippedElementGuard.refusal(
                at: point, elements: screen.elements, windowSize: window, patterns: skipped)
    }

    /// The refusal for a tap whose screen could not be read for `reason`.
    static func unreadableRefusal(reason: String) -> String {
        "The screen could not be read (\(reason)), so the tap cannot be checked against blockedApps "
            + "and skipElements. No input was sent. Retry once the screen reads (describe_screen)."
    }

    /// The names of the app Return could open from the Spotlight `elements`
    /// show: those the search field's completion holds, and the top result's
    /// tile. The completion names the app in the iPhone's language when the
    /// query does not ("Wallet — Portefeuille" on a French iPhone), so the typed
    /// name and the shown one are both checked. iOS 27 can show the top result
    /// with no heading above it (iPhone 16, 2026-12-05: "Wallet — Portefeuille"
    /// over the Portefeuille tile), so the field and the first tile count
    /// without one. Empty when Spotlight holds no query.
    static func returnCandidates(in elements: [TapPoint], windowHeight: Double) -> [String] {
        let completion = elements
            .filter { SpotlightDetector.isInSearchFieldBand($0.tapY, windowHeight: windowHeight) }
            .lazy.compactMap { SpotlightDetector.completionNames($0.text) }
            .first
        guard completion != nil || SpotlightDetector.holdsQuery(elements: elements) else { return [] }
        let tile = SpotlightAppTile.topHit(in: elements) ?? SpotlightAppTile.firstTile(in: elements)
        return (completion ?? []) + [tile?.text].compactMap { $0 }
    }

    /// The app Return would open from the Spotlight `elements` show, and why
    /// `policy` refuses it: the first of `returnCandidates` it refuses. Nil when
    /// Spotlight holds no query or every candidate may open. Return opens the
    /// top result whatever was typed, so every name it shows under is checked.
    static func refusedTopHit(
        in elements: [TapPoint], windowHeight: Double, policy: PermissionPolicy
    ) -> (app: String, reason: String)? {
        guard policy.restrictsApps else { return nil }
        let candidates = returnCandidates(in: elements, windowHeight: windowHeight)
        for name in candidates {
            if case .denied(let reason) = policy.checkAppLaunch(name) { return (name, reason) }
        }
        // The field repeats what was typed ("App Stor — Open"): only the tile names the app that opens.
        if policy.callerRules?.limitsApps == true,
           SpotlightAppTile.topHit(in: elements) ?? SpotlightAppTile.firstTile(in: elements) == nil {
            return (candidates.first ?? "an app", "Its name could not be read under its icon, and the iPhone's owner keeps "
                + "some apps closed to this app. Use the name shown under the app's icon.")
        }
        return nil
    }

    /// The keycodes that submit Spotlight's query: Return (kVK_Return) and the
    /// keypad's Enter (kVK_ANSI_KeypadEnter).
    static let returnKeycodes: Set<UInt16> = [0x24, 0x4C]

    /// Whether pressing `key`, with any modifiers, presses Return: its name
    /// ("return") or a single character typed with that key ("\n", "\r").
    static func pressesReturn(key: String) -> Bool {
        if let code = AppleScriptKeyMap.keyCode(for: key) { return returnKeycodes.contains(code) }
        guard key.count == 1, let char = key.first, let mapping = CGKeyMap.lookup(char) else { return false }
        return returnKeycodes.contains(mapping.keycode)
    }

    /// Whether typing `text` presses Return somewhere in it.
    static func typesReturn(_ text: String) -> Bool {
        text.contains { char in CGKeyMap.lookup(char).map { returnKeycodes.contains($0.keycode) } ?? false }
    }

    /// The refusal for input that presses Return, on the screen `describer`
    /// reads now, when Spotlight shows a top hit `policy` refuses. The caller
    /// says whether its input presses Return; the screen is read only then,
    /// and only when `policy` can refuse an app. Nil when the window or the
    /// screen cannot be read, as for a tap.
    static func returnRefusal(
        pressesReturn: Bool, bridge: any WindowBridging, describer: any ScreenDescribing,
        policy: PermissionPolicy
    ) -> String? {
        guard pressesReturn, policy.ownerRestrictsApps,
              let height = bridge.getWindowInfo()?.size.height,
              let screen = describer.describe(), screen.ocrFailure == nil,
              let refused = refusedTopHit(in: screen.elements, windowHeight: Double(height), policy: policy)
        else { return nil }
        return "Return would open Spotlight's top result, '\(refused.app)'. \(refused.reason) No input was sent."
    }

    /// Whether `point` is inside the icon above `label`, or on the label, with icons `scale` times their
    /// measured size.
    static func isOnIcon(_ point: CGPoint, of label: TapPoint, scale: Double) -> Bool {
        abs(Double(point.x) - label.tapX) <= iconHalfWidth * scale
            && (label.tapY - iconReach * scale ... label.tapY + labelSlack * scale).contains(Double(point.y))
    }
}
