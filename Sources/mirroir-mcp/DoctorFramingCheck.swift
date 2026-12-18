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
// ABOUTME: Doctor's check that the mirror shows the whole iPhone screen, from the frame the screen read took.
// ABOUTME: Warns when the camera cutout sits off centre, the sign of a mirror that crops one side of the phone.

import CoreGraphics
import Foundation
import ImageIO

/// A mirror can draw the phone cropped while the window is the right size,
/// so every other check passes and taps near one edge quietly miss
/// (`MirrorCropDetector`). This reads the frame doctor already captured.
enum DoctorFramingCheck {

    static let name = "Mirror framing"

    /// The check for a PNG frame of the mirror, base64-encoded as a describe
    /// returns it. Nil when the frame cannot be decoded: the screen-read check
    /// already reports a capture that failed.
    static func run(frameBase64: String) -> DoctorCheck? {
        guard let data = Data(base64Encoded: frameBase64),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return verdict(MirrorCropDetector.verdict(for: image))
    }

    /// The check for what the detector read.
    static func verdict(_ verdict: MirrorCropDetector.Verdict) -> DoctorCheck {
        switch verdict {
        case .centred:
            return DoctorCheck(name: name, status: .passed,
                               detail: "the whole iPhone screen shows", fixHint: nil)
        case .inconclusive:
            return DoctorCheck(name: name, status: .passed,
                               detail: "not measured: the top of the iPhone screen is dark or sideways",
                               fixHint: nil)
        case .offCentre(let offset):
            let side = offset > 0 ? "right" : "left"
            let percent = Int((abs(offset) * 2 * 100).rounded())
            return DoctorCheck(
                name: name, status: .warned,
                detail: "the mirror shows the iPhone screen cropped: about \(percent)% of its \(side) side is missing",
                fixHint: "Controls near the \(side) edge cannot be tapped and taps can land off. Quit iPhone "
                    + "Mirroring and open it again; if the crop stays, check the iPhone's Display Zoom "
                    + "and accessibility text size.")
        }
    }
}
