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
// ABOUTME: Pluggable, target-agnostic strategies for escaping interruptions that block input.
// ABOUTME: SessionEscapeRegistry dispatches to ordered SessionEscapePlugins (iPhone Continuity dialog, resume overlay).

import CoreGraphics
import Foundation
import HelperLib

/// iPhone Mirroring escape: dismisses a Continuity dialog — e.g. "iPhone camera
/// is not available from Mac" (the Instagram Story camera trap) or any titled
/// OK prompt — by mouse-clicking its button. A real click frees the
/// session even when CGEvent input to the device is rejected and AX-press is
/// inert on the button. It declines a plain "Connection Paused": that overlay's
/// Resume button shares the dialog buttons' titles, and clicking it activates
/// iPhone Mirroring, so `ResumeOverlayEscape` presses it instead, without
/// taking the host's focus. Applies only to mirroring targets (`MenuActionCapable`);
/// returns false (no-op) for other targets so it can share one registry.
struct ContinuityDialogEscape: SessionEscapePlugin {
    let id = "continuity-dialog"

    func attemptEscape(
        bridge: any WindowBridging, click: (CGPoint) -> Void, tag: String
    ) -> Bool {
        guard let mirroring = bridge as? MenuActionCapable,
              mirroring.sessionBlock()?.move != .pressResume,
              let point = mirroring.pausedDismissButtonPoint() else { return false }
        DebugLog.log(tag, "escape[\(id)]: mouse-clicking dismiss button at " +
            "screen=(\(Int(point.x)),\(Int(point.y)))")
        click(point)
        return true
    }
}

/// iPhone Mirroring escape: resumes the "Connection Paused" overlay via AX-press,
/// which leaves the host's front app and cursor alone. Tried after
/// `ContinuityDialogEscape`, which handles the dialogs that need a real click.
/// No-op for non-mirroring targets.
struct ResumeOverlayEscape: SessionEscapePlugin {
    static let escapeID = "resume-overlay"
    let id = ResumeOverlayEscape.escapeID

    func attemptEscape(
        bridge: any WindowBridging, click: (CGPoint) -> Void, tag: String
    ) -> Bool {
        guard let mirroring = bridge as? MenuActionCapable else { return false }
        return Self.resume(mirroring, tag: tag)
    }

    /// Press Resume on the overlay: the one way mirroir resumes a paused session,
    /// for the input preamble, `get_components` and the live viewer alike.
    /// Returns false when nothing was pressed.
    static func resume(_ mirroring: MenuActionCapable, tag: String) -> Bool {
        DebugLog.log(tag, "escape[\(escapeID)]: pressing Resume")
        return mirroring.pressResume()
    }
}

/// Ordered, target-agnostic registry of escape plugins. The first plugin that
/// acts wins; the caller re-checks the connection afterward. Register a plugin
/// here to handle a new target or interruption — no change to the input path
/// needed. Each plugin narrows the generic bridge to the capability it requires.
enum SessionEscapeRegistry {
    static let plugins: [SessionEscapePlugin] = [
        ContinuityDialogEscape(),
        ResumeOverlayEscape(),
    ]

    /// Interstitials no plugin presses anything on: a Mac prompt's OK would
    /// answer it for the user. The other screens stay open to the plugins: a
    /// dialog no phrase names (the camera trap) reads as `clearOnMac`, and its OK
    /// is what frees the session; "Unlock Your iPhone" shows on a locked iPhone,
    /// and its Connect reconnected the iPhone 16 with no passcode (2026-12-07);
    /// "iPhone in Use" stays on the Mac until Connect is pressed, and its Connect
    /// reconnected the iPhone even while it was unlocked in the user's hand
    /// (2026-12-16): the iPhone locks and the session takes it back, which the
    /// maintainer chose over leaving a remote session stopped.
    /// So each is pressed, and only a screen that stays needs the user.
    static let untouchedMoves: Set<SessionBlockMove> = [.approveOnMac, .unlockMac]

    /// Run the first applicable plugin against the current interruption.
    /// Returns true if a plugin recognized the state and acted. An interstitial
    /// in `untouchedMoves` is left for the user.
    static func attemptEscape(
        bridge: any WindowBridging, click: (CGPoint) -> Void, tag: String
    ) -> Bool {
        if let block = (bridge as? MenuActionCapable)?.sessionBlock(), untouchedMoves.contains(block.move) {
            DebugLog.log(tag, "escape: '\(block.move)' needs the user; nothing pressed")
            return false
        }
        for plugin in plugins
        where plugin.attemptEscape(bridge: bridge, click: click, tag: tag) {
            return true
        }
        return false
    }
}
