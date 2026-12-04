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
// ABOUTME: Builds a TargetContext for test doubles from a target-type string, as the per-target factories do.
// ABOUTME: Lives in the test target: production code builds contexts only through IPhoneMirroringTarget and MacOSAppTarget.

import Foundation
@testable import mirroir_mcp

extension TargetContext {

    /// A context for a test double: infers `profile`, `backtracker` and
    /// `lifecycle` from the `targetType` string through `TargetKind`, as the
    /// per-target `build()` factories set them. `ocrDescriber` is the
    /// `describer` itself unless the test supplies a separate one.
    init(
        name: String,
        targetType: String,
        bundleID: String?,
        bridge: any WindowBridging,
        input: any InputProviding,
        capture: any ScreenCapturing,
        describer: any ScreenDescribing,
        ocrDescriber: (any ScreenDescribing)? = nil,
        recorder: any ScreenRecording
    ) {
        let profile = TargetKind.profile(for: targetType)
        let backtracker: any Backtracking = profile.coordinateSystem == .mobile
            ? OCRChevronBacktracker()
            : KeyboardShortcutBacktracker.cmdBracket
        let lifecycle: any AppLifecycleHandling = profile.coordinateSystem == .mobile
            ? MirroringAppLifecycle()
            : MacOSAppLifecycle()
        self.init(
            name: name, targetType: targetType, bundleID: bundleID,
            profile: profile, bridge: bridge, input: input,
            capture: capture, describer: describer,
            ocrDescriber: ocrDescriber ?? describer, recorder: recorder,
            backtracker: backtracker, lifecycle: lifecycle
        )
    }
}
