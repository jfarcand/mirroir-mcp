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
// ABOUTME: Doctor check reporting whether this build links the relay terminal app (crates/mirroir-relay-tui).
// ABOUTME: Both answers pass: without it, `mirroir-mcp relay` prints the manual steps instead of opening the screens.

import Foundation

/// Whether `mirroir-mcp relay` can open its terminal app in this build.
enum RelayTUICheck {
    static let name = "relay TUI"

    static func run(isLinked: Bool = RelayConsoleDisplay.isLinked) -> DoctorCheck {
        isLinked
            ? DoctorCheck(name: name, status: .passed,
                          detail: "linked — `mirroir-mcp relay` opens the terminal app", fixHint: nil)
            // A valid, documented build: the same setup runs as commands.
            : DoctorCheck(name: name, status: .passed,
                          detail: "not linked — `mirroir-mcp relay` prints the manual steps", fixHint: nil)
    }
}
