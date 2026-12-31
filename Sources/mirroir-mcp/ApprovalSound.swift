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
// ABOUTME: The sound that tells the owner a question about an iPhone app waits on this Mac.
// ABOUTME: Shared by the menu app's window and the system dialog, so both sound alike.

import AppKit

/// Plays at the Mac's output volume. The system alert has a volume of its own, often too low to notice.
enum ApprovalSound {
    /// A sound macOS ships in /System/Library/Sounds.
    static let name = "Glass"

    /// Play the sound from its start, or the system alert on a Mac without it.
    static func play() {
        guard let sound = NSSound(named: name) else { return NSSound.beep() }
        // AppKit hands out one shared sound, and it refuses to play while it is still playing.
        sound.stop()
        sound.play()
    }
}
