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
// ABOUTME: Places a window on the display that shows it, for a display capture filtered to that window alone.
// ABOUTME: The second ScreenCaptureKit path when a single-window capture returns no image (reported on macOS 27.0.1).

import CoreGraphics

/// Where a window sits on a display, in that display's points.
///
/// A display capture whose filter includes only the window composites that
/// window alone, so a window covering it does not show through. Cropped to
/// `sourceRect` it is the same picture a single-window capture gives.
struct WindowDisplayCrop: Equatable {
    /// Index of the display in the list passed to `locate`.
    let displayIndex: Int
    /// The window's frame, relative to that display's origin.
    let sourceRect: CGRect

    /// The display that holds the whole window, and the window's frame on it.
    ///
    /// Frames are in the global top-left coordinates ScreenCaptureKit uses for
    /// both windows and displays. A window that no single display holds whole
    /// (off screen, or across two displays) gets nil: a clipped crop would no
    /// longer map one to one onto the window, and taps are placed from that
    /// mapping.
    static func locate(windowFrame: CGRect, displayFrames: [CGRect]) -> WindowDisplayCrop? {
        guard !windowFrame.isEmpty else { return nil }
        guard let index = displayFrames.firstIndex(where: { $0.contains(windowFrame) }) else {
            return nil
        }
        let display = displayFrames[index]
        return WindowDisplayCrop(
            displayIndex: index,
            sourceRect: windowFrame.offsetBy(dx: -display.minX, dy: -display.minY))
    }
}
