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
// ABOUTME: Doctor check that permissions.json reads, naming what is wrong and where when it does not.
// ABOUTME: A file with a typo leaves its lists out of force, which no tool call would otherwise show the owner.

import HelperLib

/// Whether the rules the owner wrote can be read.
enum PermissionFileCheck {
    static func run(_ reading: PermissionReading = PermissionFile().current()) -> DoctorCheck {
        let name = "permissions.json"
        if let problem = reading.problem {
            return DoctorCheck(name: name, status: .failed, detail: problem,
                               fixHint: "Correct the file. Until it reads, a server started now opens no app.")
        }
        let skipped = reading.config?.skipElements?.count ?? 0
        let asked = reading.config?.askApps?.count ?? 0
        let detail = reading.config == nil ? "none: read-only tools only"
            : "reads" + (asked == 0 ? "" : "; askApps (\(asked)) open only after you allow it on the Mac")
            + (skipped == 0 ? "" : "; skipElements (\(skipped)) stops exploration and live taps")
        return DoctorCheck(name: name, status: .passed, detail: detail, fixHint: nil)
    }
}
