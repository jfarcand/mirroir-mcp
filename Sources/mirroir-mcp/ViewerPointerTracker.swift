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
// ABOUTME: Turns one viewer client's RFB pointer stream into phone gestures: tap, long press, live touch drag or swipe, wheel scroll.
// ABOUTME: A press that moves less than the slop is a focus-free tap; a drag follows viewerDragMode (handback or scroll).

import CoreGraphics
import Foundation
import HelperLib

/// One thing the viewer asks the phone to do. Points are window points.
enum ViewerInputAction: Equatable, Sendable {
    case tap(CGPoint)
    case longPress(CGPoint, durationMs: Int)
    /// Press and hold (the HID path, borrowing the Mac's front for the drag).
    case touchBegin(CGPoint)
    case touchMove(CGPoint, durationMs: Int)
    case touchEnd
    /// Release a held touch whatever happened to the client.
    case touchCancel
    case swipe(from: CGPoint, to: CGPoint, durationMs: Int)
    /// Wheel clicks at a point, as a scroll offset in points.
    case scroll(at: CGPoint, dx: Double, dy: Double)
    case type(String)
    case pressKey(key: String, modifiers: [String])
    case home
    case appSwitcher
    case spotlight
    /// Resume a paused iPhone Mirroring session.
    case resume
    /// Text the client copied, for the Mac's pasteboard (and so the phone's).
    case pasteboard(String)
}

/// How a viewer press-and-drag reaches the phone (`viewerDragMode`).
typealias ViewerDragMode = RFBMirroirStatus.DragMode

/// The gesture state of one client's pointer. Pure: feed it each
/// PointerEvent with the time it arrived and the point it maps to.
struct ViewerPointerTracker {

    /// Gesture thresholds, from `TimingConstants` outside tests.
    struct Thresholds: Equatable, Sendable {
        var slopPoints = TimingConstants.viewerTapSlopPoints
        var longPressMs = TimingConstants.viewerLongPressMs
        var touchMoveMaxMs = TimingConstants.viewerTouchMoveMaxMs
        var scrollStepPoints = TimingConstants.viewerScrollStepPoints
        var dragSwipeMaxMs = TimingConstants.viewerDragSwipeMaxMs
        /// Longest long press sent, in milliseconds.
        var longPressMaxMs = TouchSession.maxMoveDurationMs
    }

    private enum Phase: Equatable {
        case idle
        /// Button down, not yet moved past the slop.
        case pressed(start: CGPoint, at: TimeInterval)
        /// A handback drag: the touch is held on the phone.
        case touching(last: CGPoint, at: TimeInterval)
        /// A scroll-mode drag: sent as one swipe on release.
        case swiping(start: CGPoint, at: TimeInterval)
    }

    /// Button 1 (left) in the RFB button mask.
    static let primaryButton: UInt8 = 1 << 0
    /// Wheel buttons 4 to 7 (up, down, left, right) in the mask.
    static let wheelUp: UInt8 = 1 << 3
    static let wheelDown: UInt8 = 1 << 4
    static let wheelLeft: UInt8 = 1 << 5
    static let wheelRight: UInt8 = 1 << 6

    let mode: ViewerDragMode
    let thresholds: Thresholds
    private var phase = Phase.idle
    private var previousMask: UInt8 = 0

    init(mode: ViewerDragMode, thresholds: Thresholds = Thresholds()) {
        self.mode = mode
        self.thresholds = thresholds
    }

    /// Whether this client holds a touch on the phone right now.
    var holdsTouch: Bool {
        if case .touching = phase { return true }
        return false
    }

    /// Feed one PointerEvent: `mask` as sent, `point` in window points,
    /// `time` in seconds. Returns the actions it completes, in order.
    mutating func handle(mask: UInt8, point: CGPoint, time: TimeInterval) -> [ViewerInputAction] {
        var actions = wheel(pressed: mask & ~previousMask, at: point)
        previousMask = mask
        let down = mask & Self.primaryButton != 0
        switch phase {
        case .idle:
            if down { phase = .pressed(start: point, at: time) }
        case .pressed(let start, let pressedAt):
            if !down {
                let heldMs = milliseconds(time - pressedAt)
                actions.append(heldMs >= thresholds.longPressMs
                    ? .longPress(start, durationMs: min(heldMs, thresholds.longPressMaxMs))
                    : .tap(start))
                phase = .idle
            } else if distance(point, start) > thresholds.slopPoints {
                switch mode {
                case .handback:
                    actions.append(.touchBegin(start))
                    actions.append(.touchMove(point, durationMs: moveDuration(time - pressedAt)))
                    phase = .touching(last: point, at: time)
                case .scroll:
                    phase = .swiping(start: start, at: pressedAt)
                }
            }
        case .touching(let last, let lastAt):
            if point != last {
                actions.append(.touchMove(point, durationMs: moveDuration(time - lastAt)))
            }
            if down {
                phase = .touching(last: point, at: point != last ? time : lastAt)
            } else {
                actions.append(.touchEnd)
                phase = .idle
            }
        case .swiping(let start, let startedAt):
            if !down {
                let duration = min(max(milliseconds(time - startedAt), thresholds.touchMoveMaxMs),
                                   thresholds.dragSwipeMaxMs)
                actions.append(.swipe(from: start, to: point, durationMs: duration))
                phase = .idle
            }
        }
        return actions
    }

    /// Forget the gesture (the client left or the frame changed size). A
    /// held touch must still be released: the returned action does that.
    mutating func reset() -> [ViewerInputAction] {
        let release: [ViewerInputAction] = holdsTouch ? [.touchCancel] : []
        phase = .idle
        previousMask = 0
        return release
    }

    private func wheel(pressed: UInt8, at point: CGPoint) -> [ViewerInputAction] {
        let step = thresholds.scrollStepPoints
        // Wheel up shows what is above: the finger moves down the screen.
        let offsets: [(UInt8, Double, Double)] = [
            (Self.wheelUp, 0, step), (Self.wheelDown, 0, -step),
            (Self.wheelLeft, step, 0), (Self.wheelRight, -step, 0),
        ]
        return offsets.compactMap { bit, dx, dy in
            pressed & bit != 0 ? .scroll(at: point, dx: dx, dy: dy) : nil
        }
    }

    private func moveDuration(_ seconds: TimeInterval) -> Int {
        min(max(milliseconds(seconds), TouchSession.minMoveDurationMs), thresholds.touchMoveMaxMs)
    }

    private func milliseconds(_ seconds: TimeInterval) -> Int {
        Int((max(seconds, 0) * 1000).rounded())
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot(Double(a.x - b.x), Double(a.y - b.y))
    }
}

/// Viewer input waiting for the tool loop, with motion coalesced: while one
/// call runs, consecutive touch moves collapse to the latest point, wheel
/// clicks add up, and typed characters join into one string.
struct ViewerInputQueue {

    /// One queued action and the frame size its points were computed on.
    struct Item: Equatable, Sendable {
        var action: ViewerInputAction
        var frameWindowSize: CGSize?
        /// The access token of the client that sent it; nil for the owner's own viewer.
        var authority: ViewerSessionAuthority?
    }

    /// Longest coalesced touch move, in milliseconds.
    let maxMoveMs: Int
    private(set) var items: [Item] = []

    init(maxMoveMs: Int = TimingConstants.viewerTouchMoveMaxMs) {
        self.maxMoveMs = maxMoveMs
    }

    var isEmpty: Bool { items.isEmpty }

    /// Queue `action`, merged into the last queued item when they coalesce and
    /// come from the same client.
    mutating func append(_ action: ViewerInputAction, frameWindowSize: CGSize?,
                         authority: ViewerSessionAuthority? = nil) {
        if let last = items.last, last.authority == authority, let merged = merge(last.action, action) {
            items[items.count - 1] = Item(action: merged, frameWindowSize: frameWindowSize ?? last.frameWindowSize,
                                          authority: authority)
        } else {
            items.append(Item(action: action, frameWindowSize: frameWindowSize, authority: authority))
        }
    }

    /// Remove every item whose action matches `shouldRemove`; how many went.
    mutating func removeAll(where shouldRemove: (ViewerInputAction) -> Bool) -> Int {
        let before = items.count
        items.removeAll { shouldRemove($0.action) }
        return before - items.count
    }

    /// The oldest item, removed.
    mutating func popFirst() -> Item? {
        items.isEmpty ? nil : items.removeFirst()
    }

    private func merge(_ earlier: ViewerInputAction, _ later: ViewerInputAction) -> ViewerInputAction? {
        switch (earlier, later) {
        case (.touchMove(_, let first), .touchMove(let point, let second)):
            return .touchMove(point, durationMs: min(first + second, maxMoveMs))
        case (.scroll(let at, let dx1, let dy1), .scroll(_, let dx2, let dy2)):
            return .scroll(at: at, dx: dx1 + dx2, dy: dy1 + dy2)
        case (.type(let first), .type(let second)):
            return .type(first + second)
        default:
            return nil
        }
    }
}
