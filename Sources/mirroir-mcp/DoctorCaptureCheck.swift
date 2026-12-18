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
// ABOUTME: Doctor's end-to-end proof that the iPhone screen can be read: one capture of the mirror, then OCR on it.
// ABOUTME: Catches a Screen Recording grant that is on but not yet in effect, which the permission bit alone reports as fine.

import CoreGraphics
import Foundation

/// A Screen Recording grant takes effect only once the app holding it
/// restarts; until then capture returns nothing or a blank frame while the
/// permission check passes. This check reads the mirror once, the way every
/// tool does, and reports what came back.
enum DoctorCaptureCheck {

    static let name = "Screen read"

    /// Capture the mirror and OCR it, read-only: nothing is tapped or typed.
    /// A frame that reads also gets the framing check (`DoctorFramingCheck`).
    static func run(grantee: HostApp.Grantee?) -> [DoctorCheck] {
        let target = IPhoneMirroringTarget.build(config: nil, launchPolicy: nil)
        let size = target.bridge.getWindowInfo()?.size
        let result = target.ocrDescriber.describe(settleTimeoutUs: 0)
        let read = verdict(result, windowSize: size, grantee: grantee,
                           miss: result == nil ? CaptureStats.shared.lastMiss() : nil)
        guard read.status == .passed, let result,
              let framing = DoctorFramingCheck.run(frameBase64: result.screenshotBase64) else { return [read] }
        return [read, framing]
    }

    /// The check for what one describe of the mirror returned.
    static func verdict(_ result: ScreenDescriber.DescribeResult?, windowSize: CGSize?,
                        grantee: HostApp.Grantee?, miss: CaptureMiss? = nil) -> DoctorCheck {
        let restart = PermissionGuidance.restart(grantee) + ": a Screen Recording grant takes effect only after a restart."
        let dimensions = windowSize.map { "\(Int($0.width))x\(Int($0.height))" } ?? "unknown size"
        guard let result else {
            let detail = miss.map { "no frame captured: \($0.explanation)" } ?? "no frame captured"
            if let miss, case .displayAsleep = miss {
                return DoctorCheck(name: name, status: .failed, detail: detail,
                                   fixHint: CaptureHealthLine.wakeTheDisplay + ", then run doctor again.")
            }
            return DoctorCheck(name: name, status: .failed, detail: detail,
                               fixHint: "Screen Recording is on but capture returned nothing: \(restart)")
        }
        if let failure = result.ocrFailure {
            return DoctorCheck(name: name, status: .failed,
                               detail: "capture ok \(dimensions), OCR failed: \(failure)",
                               fixHint: "Text recognition did not run. Run doctor again; if it still "
                                   + "fails, report it with `mirroir-mcp doctor --json`.")
        }
        if result.screenBlank {
            return DoctorCheck(name: name, status: .failed, detail: "blank frame \(dimensions)",
                               fixHint: "The captured frame is empty. If Screen Recording was just "
                                   + "turned on, \(restart) Otherwise wait for the iPhone screen to "
                                   + "draw and run doctor again.")
        }
        if result.elements.isEmpty {
            return DoctorCheck(name: name, status: .warned,
                               detail: "capture ok \(dimensions), OCR found no text",
                               fixHint: "Open an app with text on the iPhone and run doctor again.")
        }
        return DoctorCheck(name: name, status: .passed,
                           detail: "capture ok \(dimensions), OCR \(result.elements.count) boxes",
                           fixHint: nil)
    }
}
