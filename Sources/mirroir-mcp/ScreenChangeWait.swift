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
// ABOUTME: Waits until the screen stops reading as a read taken before an action, for expect_change.
// ABOUTME: A change is a different screen as the explorer tells screens apart, so OCR jitter is no change.

import Foundation
import HelperLib

/// Polls the screen until it differs from a baseline read, or a deadline passes.
enum ScreenChangeWait {

    /// The first pause between reads; each later pause doubles, up to `maxPollUs`.
    static let initialPollUs: useconds_t = 200_000
    /// The longest pause between reads.
    static let maxPollUs: useconds_t = 2_000_000

    /// How the wait ended: whether the screen changed, and the sentence that
    /// says so, ending with the screen as it was last read.
    struct Outcome: Equatable {
        let changed: Bool
        let text: String
    }

    /// Read the screen through `describer` until it no longer reads as
    /// `baseline`, for at most `timeoutSeconds`; one read is always taken,
    /// even past the deadline, so a change that is already there is seen.
    ///
    /// The screen has changed when it is no longer the same screen by
    /// `StructuralFingerprint.areEquivalent`, the test the explorer tells
    /// screens apart with: the clock, counters and badges are left out, and a
    /// few words OCR reads differently from one frame to the next (text inside
    /// icon artwork) do not make another screen. A change of a word or two in
    /// place is therefore not seen; `expect` with the new text checks that.
    static func run(
        from baseline: [TapPoint], timeoutSeconds: Int, describer: any ScreenDescribing,
        isCancelled: () -> Bool,
        clock: () -> CFAbsoluteTime = { CFAbsoluteTimeGetCurrent() },
        pause: (useconds_t) -> Void = { usleep($0) }
    ) -> Outcome {
        let start = clock()
        let deadline = start + Double(timeoutSeconds)
        let before = textElements(baseline)
        var pollUs = initialPollUs
        var last: ScreenDescriber.DescribeResult?
        repeat {
            if isCancelled() {
                return Outcome(changed: false, text: "the wait for the screen to change was cancelled")
            }
            if let read = describer.describe() {
                last = read
                if !StructuralFingerprint.areEquivalent(before, textElements(read.elements)) {
                    let seconds = String(format: "%.1f", max(0, clock() - start))
                    return Outcome(changed: true, text: "the screen changed after \(seconds)s."
                        + ActionExpectation.screenNowMarker + InlineStepRunner.screenText(read))
                }
            }
            guard clock() < deadline else { break }
            pause(pollUs)
            pollUs = min(pollUs * 2, maxPollUs)
        } while true
        let screen = last.map { ActionExpectation.screenNowMarker + InlineStepRunner.screenText($0) }
            ?? " The screen could not be read."
        return Outcome(changed: false, text: "the screen still read the same after \(timeoutSeconds)s, "
            + "so the action did not lead to another screen (the clock, counters, badges and "
            + "a few words OCR reads differently are not counted)."
            + screen)
    }

    /// The elements a change is judged on: the placeholder names of unlabeled
    /// icons are left out, since icon detection is not stable from one frame
    /// to the next and names no text the screen shows.
    static func textElements(_ elements: [TapPoint]) -> [TapPoint] {
        elements.filter { $0.text != CoreMLElementDetector.iconLabel }
    }
}
