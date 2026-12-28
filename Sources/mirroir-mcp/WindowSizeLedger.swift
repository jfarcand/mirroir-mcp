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
// ABOUTME: The window size each caller last read each target at, so a coordinate action can tell
// ABOUTME: whether its point came from a window of the same size (carnet#106).

import CoreGraphics
import Foundation
import os

/// The size of each target's window when its screen was last read (a describe or a
/// screenshot). Coordinates in a reply are window points of that size: after the user
/// or the app resizes the window, the same point lands elsewhere. Kept per caller: one
/// client's read of the resized window says nothing of the points another still holds.
enum WindowSizeLedger {
    private static let sizes = OSAllocatedUnfairLock(initialState: [ToolCaller: [String: CGSize]]())

    /// A change smaller than this, in points, is window-server rounding, not a resize.
    static let tolerance: CGFloat = 1.5

    /// Remember the size a read saw. A read made for a viewer call is not
    /// the agent's read, so it leaves the ledger alone.
    static func record(target: String, size: CGSize) {
        guard ViewerCallScope.current == nil else { return }
        let caller = ToolCaller.current
        sizes.withLock { $0[caller, default: [:]][target] = size }
    }

    static func lastRead(target: String) -> CGSize? {
        let caller = ToolCaller.current
        return sizes.withLock { $0[caller]?[target] }
    }

    static func forget(target: String) {
        let caller = ToolCaller.current
        sizes.withLock { $0[caller]?[target] = nil }
    }

    /// Why a point action must not run on a window now `current`, or nil when the last
    /// read was at the same size (or nothing was read yet). A viewer call is judged
    /// against the frame it was computed on instead of the agent's last read.
    static func refusal(target: String, current: CGSize) -> String? {
        if let viewer = ViewerCallScope.current {
            guard let frame = viewer.frameWindowSize, differs(frame, current) else { return nil }
            return "The '\(target)' window is now \(describe(current)) points; the viewer's frame showed it at "
                + "\(describe(frame)). Nothing was sent: the next frame shows the window as it is."
        }
        guard let read = lastRead(target: target), differs(read, current) else { return nil }
        return "The '\(target)' window is now \(describe(current)) points; the screen was last read at "
            + "\(describe(read)), so coordinates from that read point elsewhere now. Nothing was sent. "
            + "Describe the screen again and use its coordinates."
    }

    /// Whether two window sizes differ by more than rounding.
    static func differs(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) > tolerance || abs(lhs.height - rhs.height) > tolerance
    }

    private static func describe(_ size: CGSize) -> String {
        "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
    }
}
