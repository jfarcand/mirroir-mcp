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
// ABOUTME: Why a screen capture of the target returned no image, so check_health and doctor can name it.
// ABOUTME: Keeps "Screen Recording is off" apart from a capture that failed with the grant in place.

import CoreGraphics
import Foundation

/// Why `ScreenCapture` returned no image.
enum CaptureMiss: Equatable, Sendable {
    /// The target's window was not found.
    case noWindow
    /// ScreenCaptureKit gave no image, and the `screencapture` fallback was
    /// not tried because it reads only the front window and the target was
    /// not in front.
    case targetNotInFront(WindowShotFailure)
    /// ScreenCaptureKit gave no image, and `screencapture` gave none either.
    case screencaptureFailed(WindowShotFailure)
    /// ScreenCaptureKit gave no image while every display was asleep: no
    /// window can be captured until a display wakes, so no fallback runs.
    case displayAsleep(WindowShotFailure)

    /// One clause for a health or doctor line.
    var explanation: String {
        switch self {
        case .noWindow:
            return "the mirroring window was not found"
        case .targetNotInFront(let failure):
            return "ScreenCaptureKit returned no image (\(failure.rawValue)), and the screencapture "
                + "fallback reads only the front window, which iPhone Mirroring was not"
        case .screencaptureFailed(let failure):
            return "ScreenCaptureKit returned no image (\(failure.rawValue)), "
                + "and the screencapture fallback returned none either"
        case .displayAsleep(let failure):
            return "ScreenCaptureKit returned no image (\(failure.rawValue)) because the Mac's display "
                + "is asleep, and nothing can be captured until it wakes"
        }
    }
}

/// check_health's screen-capture line.
enum CaptureHealthLine {

    /// How the line of a capture that failed with the grant in place starts, after its mark.
    static let noImage = "Screen capture returned no image"

    /// The line for one capture attempt. A capture with no image blames the
    /// Screen Recording permission only when the permission is not known to
    /// be granted; with the grant in place it names what failed instead.
    static func line(captureMs: Int, captured: Bool, miss: CaptureMiss?,
                     screenRecordingGranted: Bool?, grantee: HostApp.Grantee?) -> String {
        if captured { return "[ok] Screen capture working (\(captureMs) ms)" }
        if let miss, case .displayAsleep = miss {
            return "[FAIL] \(noImage): " + miss.explanation
                + ". " + wakeTheDisplay + ", then run check_health again."
        }
        guard screenRecordingGranted == true, let miss else {
            return "[FAIL] Screen capture failed — "
                + PermissionGuidance.hint(.screenRecording, grantee: grantee)
        }
        let base = "[FAIL] \(noImage) although Screen Recording is granted: "
            + miss.explanation + "."
        switch miss {
        case .noWindow:
            return base
        case .targetNotInFront:
            return base + " Bring iPhone Mirroring to the front and run check_health again."
        case .screencaptureFailed:
            return base + " If Screen Recording was just turned on, "
                + PermissionGuidance.restart(grantee) + "."
        case .displayAsleep:
            return base + " " + wakeTheDisplay + ", then run check_health again."
        }
    }

    /// What the user does about a sleeping display.
    static let wakeTheDisplay = "Wake the Mac's display (and unlock the Mac if it is locked)"

    /// Whether Screen Recording is granted to this process; nil where the
    /// pre-check is not available (before macOS 15).
    static func screenRecordingGranted() -> Bool? {
        if #available(macOS 15.0, *) { return CGPreflightScreenCaptureAccess() }
        return nil
    }
}

/// What is known about the last screen capture, for wording a failed read.
struct CaptureDiagnosis: Equatable {
    /// Whether Screen Recording is granted; nil where it cannot be checked.
    let screenRecordingGranted: Bool?
    /// Why the last capture returned no image, if it did.
    let miss: CaptureMiss?
    /// Who holds the grant, for the instructions.
    let grantee: HostApp.Grantee?

    /// Nothing known: the read failure falls back to its plain wording.
    static let unknown = CaptureDiagnosis(screenRecordingGranted: nil, miss: nil, grantee: nil)

    /// This process's grant and the last capture it recorded.
    static func current() -> CaptureDiagnosis {
        CaptureDiagnosis(screenRecordingGranted: CaptureHealthLine.screenRecordingGranted(),
                         miss: CaptureStats.shared.lastMiss(), grantee: HostApp.current)
    }
}
