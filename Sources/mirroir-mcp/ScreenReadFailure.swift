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
// ABOUTME: Words the error for a screen read that returned nothing, from the state the target's window is in.
// ABOUTME: Names the cause it can see: a minimized window, Screen Recording not granted, or what returned no image.

import Foundation
import HelperLib

/// The message for a screenshot or a screen description that could not be taken.
enum ScreenReadFailure {

    /// `what` failed (a full sentence), on the target named `targetName` whose
    /// window is in `state`. A minimized window shows nothing to read, and an
    /// app that is not running has no window; no read brings either back, so
    /// the message says who has to.
    ///
    /// For a window that is there, the capture's own diagnosis decides: no
    /// Screen Recording grant is named with how to give it, and a capture that
    /// failed with the grant in place says what returned nothing. Only with
    /// neither known does it fall back to asking whether the window is visible.
    static func message(_ what: String, targetName: String, state: WindowState,
                        capture: CaptureDiagnosis = .current()) -> String {
        switch state {
        case .minimized:
            return "\(what) The '\(targetName)' window is minimized, so it shows nothing to read. "
                + "The user must bring it back from the Dock. " + AgentInstruction.waitForUser
        case .notRunning:
            return "\(what) '\(targetName)' is not running, so there is no screen to read. "
                + "The user must open iPhone Mirroring. " + AgentInstruction.waitForUser
        case .connected, .paused, .noWindow:
            if let miss = capture.miss, case .displayAsleep = miss {
                return "\(what) The capture returned no image: \(miss.explanation). "
                    + "The user must wake the Mac's display, and unlock the Mac if it is locked. "
                    + AgentInstruction.waitForUser
            }
            if capture.screenRecordingGranted == false {
                return "\(what) Screen Recording is not granted, so the screen cannot be read. "
                    + PermissionGuidance.hint(.screenRecording, grantee: capture.grantee) + " "
                    + AgentInstruction.waitForUser
            }
            if let miss = capture.miss, miss != .noWindow {
                return "\(what) The capture returned no image: \(miss.explanation)."
            }
            return "\(what) Is the '\(targetName)' window visible?"
        }
    }
}
