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
// ABOUTME: Every input a connected app sends passes here, which keeps it out of the iPhone apps its owner closed to it.
// ABOUTME: Reads the screen before each tap, drag and Return of such an app; the owner's own input goes straight through.

import CoreGraphics
import Foundation
import HelperLib

/// Wraps an `InputProviding` and checks each action of an app whose owner keeps some iPhone app closed
/// to it. `launch_app` and `open_url` ask by name; this closes the other ways an app opens: its icon,
/// Spotlight's top result, the App Switcher, the App Library and Control Center.
///
/// A link or a button inside an app that may open can still open another: no read of the screen tells
/// where it leads.
final class CallerInput: InputProviding, @unchecked Sendable {
    // @unchecked Sendable: every stored property is immutable and used on the tool-call thread.

    /// How far from the top and bottom edges, in points, iOS takes a drag for itself: the home
    /// indicator's area below, the status bar above.
    static let edgeBand = 34.0

    /// The keys such an app may press with Command: those that edit text, move in it or go Home. Others,
    /// the digits above all, are iPhone Mirroring's own and show every app or Control Center; Q, W, H and
    /// M act on its window on this Mac.
    static let commandKeys: Set<UInt16> = Set(
        ("abcdefgijklnoprstuvxyz".map(String.init) + ["[", "]", "left", "right", "up", "down", "delete", MirroringShortcutKeys.home])
            .compactMap(CGKeyMap.keycode(named:)))

    /// V, which pastes with Command: what was copied on the iPhone, or on the owner's Mac, then shows.
    static let pasteKeycode: UInt16 = 0x09

    /// Set while a procedure of mirroir's own drives the phone (force-quit, Control Center): it asked
    /// about its app or its switch before it began, and moves through screens closed to the caller.
    @TaskLocal static var ownProcedure: CallerNeed?

    private let wrapped: any InputProviding
    private let bridge: any WindowBridging
    private let describer: any ScreenDescribing
    private let front: FrontApp

    /// - Parameter front: Told of what opens and leaves apps; the bridge's own, which sees its menu items.
    init(wrapping input: any InputProviding, bridge: any WindowBridging, describer: any ScreenDescribing,
         front: FrontApp = FrontApp()) {
        self.wrapped = input
        self.bridge = bridge
        self.describer = describer
        self.front = front
    }

    /// What an action does where it lands.
    private enum Contact {
        /// Presses one point, and opens what is there.
        case press
        /// Moves, or holds long enough to rearrange: on the Home Screen both reach every app.
        case move
    }

    /// The rules this action is checked against, or nil when it goes straight through.
    private var limits: CallerRules? {
        guard Self.ownProcedure == nil, let rules = CallerScope.rules?(), rules.limitsApps else { return nil }
        return rules
    }

    /// Why the running caller may send no input at all, or nil. A long call asks at each action, so a
    /// change of its rules stops it: they were asked once when the call began.
    private var stopped: String? {
        guard let rules = CallerScope.rules?() else { return nil }
        return rules.allows(Self.ownProcedure ?? .tapAndType) ? nil : rules.refusal(tool: "tap") ?? AgentInstruction.ownerChangesAccess
    }

    /// Why the caller may not touch the screen at `point`, or nil.
    private func refusal(_ contact: Contact, x: Double, y: Double) -> String? {
        if let stopped { return stopped }
        guard let rules = limits else {
            // Another caller's rules read this later: a press at Home may have opened an app.
            front.press()
            return nil
        }
        guard let size = bridge.getWindowInfo()?.size else { return Self.unread("the window is not available") }
        if contact == .move, y < Self.edgeBand || y > Double(size.height) - Self.edgeBand {
            return Self.refused("a drag from the edge of the screen reaches every app")
        }
        let screen: Screen
        switch read(windowSize: size) {
        case .success(let read): screen = read
        case .failure(let unread): return unread.message
        }
        let refusal = Self.refusal(contact == .press, at: CGPoint(x: x, y: y), screen: screen, rules: rules)
        if refusal == nil { front.press() }
        return refusal
    }

    /// A screen as read for a check.
    struct Screen {
        let elements: [TapPoint]
        let windowSize: CGSize
        /// Whether it is the Home Screen, or may be: `FrontApp` says it was left there.
        let isHome: Bool
        /// Whether an app opened by name shows. Elsewhere a folder of the Home Screen may.
        let isKnownApp: Bool

        init(elements: [TapPoint], windowSize: CGSize, front: FrontApp.State = .app) {
            isKnownApp = front == .app
            self.elements = elements
            self.windowSize = windowSize
            isHome = front == .left
                || SpotlightDetector.isHomeScreenVisible(elements: elements, windowHeight: Double(windowSize.height))
                || HomeScreenLayout.showsIconGrid(elements, windowWidth: Double(windowSize.width))
        }

        /// Whether Spotlight shows: a heading of its own, or a search field saying Return opens its result.
        /// iOS 27 can show the result with no heading above it.
        var isSpotlight: Bool {
            SpotlightDetector.isSpotlightVisible(elements: elements)
                || completions.contains { SpotlightDetector.completionNames($0)?.count == 1 }
        }

        /// The texts where Spotlight's search field sits.
        var completions: [String] {
            elements.filter { SpotlightDetector.isInSearchFieldBand($0.tapY, windowHeight: Double(windowSize.height)) }
                .map(\.text)
        }
    }

    private struct Unread: Error { let message: String }

    /// Read the screen, settled unless an app is known to be in front: a frame of the app being left
    /// must not pass for the Home Screen that comes.
    private func read(windowSize: CGSize) -> Result<Screen, Unread> {
        let state = front.state
        guard let screen = describer.describe(settleTimeoutUs: state == .app ? 0 : EnvConfig.frameSettleTimeoutUs) else {
            return .failure(Unread(message: Self.unread("no frame was captured")))
        }
        if let reason = screen.unfitForSafetyCheck { return .failure(Unread(message: Self.unread(reason))) }
        if screen.screenBlank || (state != .app && screen.elements.isEmpty) {
            return .failure(Unread(message: Self.unread("nothing was read on it")))
        }
        return .success(Screen(elements: screen.elements, windowSize: windowSize, front: state))
    }

    /// Why `rules` refuse a touch at `point` of `screen`, or nil. `presses` is false for a drag, a scroll
    /// or a long press.
    static func refusal(_ presses: Bool, at point: CGPoint, screen: Screen, rules: CallerRules) -> String? {
        if screen.isSpotlight { return refused("the screen shows Spotlight, which opens any app") }
        if ControlCenterNetwork.isConnectivityPage(screen.elements, phrases: .live) {
            return refused("the screen shows Control Center, which changes the iPhone's settings")
        }
        let settings = SystemPhrases.live.settingsNames
        let scale = BlockedAppTapGuard.iconScale(windowWidth: Double(screen.windowSize.width))
        let texts = screen.elements.filter { $0.text != CoreMLElementDetector.iconLabel }
        func names(_ texts: [TapPoint]) -> [String] {
            texts.filter { BlockedAppTapGuard.isOnIcon(point, of: $0, scale: scale) }
                .map { $0.text.trimmingCharacters(in: .whitespaces) }
        }
        let read = names(texts)
        guard screen.isHome else {
            // Most apps have a Settings of their own, so in one opened by name the word names nothing closed.
            let closed = screen.isKnownApp ? [] : settings
            guard let name = read.first(where: { rules.closes(named: $0, settingsNames: closed) }),
                  let refusal = rules.refusal(app: name, settingsNames: closed) else { return nil }
            return AppNameKey.contains(closed, name)
                ? refusal + " If it is a button of the app in front, open that app with launch_app first." : refusal
        }
        guard presses else { return refused("moving the Home Screen reaches every app") }
        if let pill = SpotlightDetector.homeSearchPill(in: screen.elements, windowHeight: Double(screen.windowSize.height)),
           Double(point.y) > pill.tapY - BlockedAppTapGuard.labelSlack * scale {
            return refused("neither the search button nor an icon in the Dock says which app it opens")
        }
        // The pill with its magnifier read apart, or not at all.
        guard !read.contains(where: { SpotlightDetector.beforeSearchLabel($0) != nil }) else {
            return refused("the search button opens Spotlight, which opens any app")
        }
        // A text that names a closed app counts wherever it is drawn; one drawn on an icon is not the
        // name of an app the owner did not list.
        var closedByName = rules
        closedByName.otherApps = true
        if let refusal = read.lazy.compactMap({ closedByName.refusal(app: $0, settingsNames: settings) }).first {
            return refusal
        }
        let apps = names(BlockedAppTapGuard.iconNames(in: texts, scale: scale))
        guard !apps.isEmpty else { return refused("no name under that point says which app it opens") }
        return apps.lazy.compactMap { rules.refusal(app: $0, settingsNames: settings) }.first
    }

    private static func refused(_ reason: String) -> String {
        "No input was sent: the iPhone's owner keeps some apps closed to this app, and \(reason). "
            + "Open an app with launch_app. " + AgentInstruction.ownerChangesAccess
    }

    private static func unread(_ reason: String) -> String {
        "No input was sent: the iPhone's owner keeps some apps closed to this app, and the screen could not be "
            + "read to check it (\(reason)). Retry once describe_screen reads it."
    }

    /// Why the caller may not press Return now, or nil: in Spotlight it opens the top result.
    private func returnRefusal(_ presses: Bool) -> String? {
        if let stopped { return stopped }
        guard presses, let rules = limits else { return nil }
        guard let size = bridge.getWindowInfo()?.size else { return Self.unread("the window is not available") }
        switch read(windowSize: size) {
        case .failure(let unread): return unread.message
        case .success(let screen):
            let settings = SystemPhrases.live.settingsNames
            let namesClosed = screen.completions.compactMap(SpotlightDetector.completionNames).joined()
                .contains { rules.closes(named: $0, settingsNames: settings) }
            return screen.isSpotlight || screen.isHome || namesClosed
                ? Self.refused("the screen may show Spotlight, which opens any app") : nil
        }
    }

    /// Why the caller may not press `keycode` with Command, or nil.
    private func commandRefusal(_ keycode: UInt16?) -> String? {
        if let rules = CallerScope.rules?(), Self.ownProcedure == nil, keycode == Self.pasteKeycode, !rules.allows(.readCopiedText) {
            return "No input was sent: pasting shows what was copied, and the iPhone's owner did not allow this app "
                + "to read copied text. Type with type_text instead. " + AgentInstruction.ownerChangesAccess
        }
        guard limits != nil, !(keycode.map(Self.commandKeys.contains) ?? false) else { return nil }
        return Self.refused("that shortcut may show every app")
    }

    // MARK: - InputProviding

    func tap(x: Double, y: Double, cursorMode: CursorMode?) -> String? {
        refusal(.press, x: x, y: y) ?? wrapped.tap(x: x, y: y, cursorMode: cursorMode)
    }

    func swipe(fromX: Double, fromY: Double, toX: Double, toY: Double,
               durationMs: Int, cursorMode: CursorMode?) -> String? {
        refusal(.move, x: fromX, y: fromY)
            ?? wrapped.swipe(fromX: fromX, fromY: fromY, toX: toX, toY: toY, durationMs: durationMs, cursorMode: cursorMode)
    }

    func drag(fromX: Double, fromY: Double, toX: Double, toY: Double,
              durationMs: Int, cursorMode: CursorMode?) -> String? {
        refusal(.move, x: fromX, y: fromY)
            ?? wrapped.drag(fromX: fromX, fromY: fromY, toX: toX, toY: toY, durationMs: durationMs, cursorMode: cursorMode)
    }

    func longPress(x: Double, y: Double, durationMs: Int, cursorMode: CursorMode?) -> String? {
        refusal(.move, x: x, y: y) ?? wrapped.longPress(x: x, y: y, durationMs: durationMs, cursorMode: cursorMode)
    }

    func doubleTap(x: Double, y: Double, cursorMode: CursorMode?) -> String? {
        refusal(.press, x: x, y: y) ?? wrapped.doubleTap(x: x, y: y, cursorMode: cursorMode)
    }

    func shake() -> TypeResult { stopped.map { TypeResult(success: false, error: $0) } ?? wrapped.shake() }

    func typeText(_ text: String) -> TypeResult {
        returnRefusal(BlockedAppTapGuard.typesReturn(text)).map { TypeResult(success: false, error: $0) }
            ?? wrapped.typeText(text)
    }

    func rememberKeyboardLayout(_ name: String) -> String? { wrapped.rememberKeyboardLayout(name) }

    func pressKey(keyName: String, modifiers: [String]) -> TypeResult {
        let command = modifiers.contains { $0.lowercased() == MirroringShortcutKeys.modifier }
        let refusal = (command ? commandRefusal(CGKeyMap.keycode(named: keyName)) : nil)
            ?? returnRefusal(BlockedAppTapGuard.pressesReturn(key: keyName))
        if refusal == nil, command, MirroringShortcutKeys.leavesApp(CGKeyMap.keycode(named: keyName)) { front.leave() }
        return refusal.map { TypeResult(success: false, error: $0) }
            ?? wrapped.pressKey(keyName: keyName, modifiers: modifiers)
    }

    func launchApp(name: String) -> String? { opening { wrapped.launchApp(name: name) } }

    func openURL(_ url: String) -> String? { opening { wrapped.openURL(url) } }

    /// Run `open`, which opens an app by name; once it has, that app is in front.
    private func opening(_ open: () -> String?) -> String? {
        if let stopped { return stopped }
        let failure = open()
        if failure == nil { front.open() }
        return failure
    }

    func ensureConnected(tag: String) -> String? { wrapped.ensureConnected(tag: tag) }

    /// Lifting a held finger is always let through: a refusal must never leave it down.
    func touch(_ command: TouchCommand) -> Result<TouchOutcome, TouchSessionError> {
        if case .begin(let x, let y) = command, let message = refusal(.move, x: x, y: y) {
            return .failure(.rejected(message))
        }
        if case .move = command, let stopped { return .failure(.rejected(stopped)) }
        return wrapped.touch(command)
    }

    func gesture(_ request: GestureRequest) -> String? {
        refusal(.move, x: request.x, y: request.y) ?? wrapped.gesture(request)
    }

    func holdKeys(_ request: HeldKeysRequest) -> String? {
        if request.keys.contains(where: { $0.modifier == .maskCommand }) {
            if limits != nil { return Self.refused("a held Command key reaches iOS's own shortcuts") }
            if let refusal = request.keys.lazy.compactMap({ self.commandRefusal($0.keycode) }).first { return refusal }
        }
        if let drag = request.drag, let message = refusal(.move, x: drag.fromX, y: drag.fromY) { return message }
        if let refusal = returnRefusal(request.keys.contains { BlockedAppTapGuard.returnKeycodes.contains($0.keycode) }) {
            return refusal
        }
        if request.keys.contains(where: { MirroringShortcutKeys.leavesApp($0.keycode) }) { front.leave() }
        return wrapped.holdKeys(request)
    }
}
