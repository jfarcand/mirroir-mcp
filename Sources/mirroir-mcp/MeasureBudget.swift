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
// ABOUTME: Turns the seconds a measure may wait into the number of screen reads it makes.
// ABOUTME: Shared by the measure tool and the measure step, so both refuse a length no wait can have.

import Foundation

/// How long a `measure` waits for its text, counted in screen reads.
enum MeasureBudget {

    /// Screen reads per second of waiting.
    static let pollsPerSecond = 2.0

    /// The screen reads `seconds` of waiting allow, or nil when `seconds` is no
    /// length of time: negative, not a number, or more reads than `Int` counts.
    /// Converted exactly: `Int(_:)` traps on a value no integer holds, and a
    /// negative count traps the range the reads loop over.
    static func polls(forSeconds seconds: Double) -> Int? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return Int(exactly: (seconds * pollsPerSecond).rounded(.towardZero))
    }

    /// The refusal for a wait of `seconds` that `polls(forSeconds:)` cannot count.
    static func refusal(seconds: Double) -> String {
        "A measure cannot wait \(seconds) seconds: give max_seconds as a number of seconds, 0 or more."
    }
}
