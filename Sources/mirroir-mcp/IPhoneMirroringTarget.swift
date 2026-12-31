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
// ABOUTME: Self-contained target module for real iPhone control via macOS iPhone Mirroring.
// ABOUTME: Owns its profile, legacy config-type strings, target-specific guidance, and TargetContext builder.

import Foundation
import HelperLib

/// Self-contained bundle for the iPhone-Mirroring target. Declares its config-type
/// name, its profile constant (including user-facing error messages), and the
/// `build` factory used by the TargetKind registry. Adding iPhone-specific
/// behavior means editing this file — no other target is affected.
enum IPhoneMirroringTarget {
    /// Config-type string emitted in `targets.json`.
    static let configTypeName = "iphone-mirroring"

    /// Layout zones for a portrait iPhone Mirroring window (standard 410×890).
    /// The status bar sits at the top ~9% of the window; the home indicator /
    /// tab bar at the bottom ~5%; the back chevron at ~(11.2%, 13.5%).
    static let portraitZones = LayoutZones(
        safeZone: SafeZoneConfig(minTapYFraction: 0.09, maxTapYFraction: 0.95),
        backButtonFallback: BackButtonFallback(xFraction: 0.112, yFraction: 0.135),
        statusBarZoneFraction: 0.10,
        navBarZoneFraction: 0.12,
        tabBarZoneFraction: 0.85
    )

    /// Layout zones for a landscape iPhone Mirroring window (standard 868×440).
    /// The iOS landscape status bar is thin (~32pt of ~440pt ≈ 7%) or absent on
    /// full-bleed apps; the back chevron (when present) sits near the top-left
    /// corner at roughly the same X fraction but a smaller Y fraction because
    /// the viewport is shorter.
    static let landscapeZones = LayoutZones(
        safeZone: SafeZoneConfig(minTapYFraction: 0.04, maxTapYFraction: 0.96),
        backButtonFallback: BackButtonFallback(xFraction: 0.057, yFraction: 0.10),
        statusBarZoneFraction: 0.05,
        navBarZoneFraction: 0.08,
        tabBarZoneFraction: 0.88
    )

    /// The capability profile for every iPhone-Mirroring target.
    static let profile = TargetProfile(
        name: configTypeName,
        displayName: "iPhone Mirroring",
        coordinateSystem: .mobile,
        cursorMode: .direct,
        // Every operation is the iPhone's own. Safari implements Cmd+L
        // (verified on-device), so open_url drives it exactly like a scenario's
        // `open_url:` step: launch, Cmd+L, type, Return.
        operations: Set(TargetOperation.allCases),
        defaultStrategy: .mobile,
        layoutZones: { orientation in
            orientation == .landscape ? landscapeZones : portraitZones
        }
    )

    /// The input path every entry point that drives the mirror builds (the MCP
    /// target, `test`, `compile` and `record`): taps and keys go to the
    /// mirror's window by SkyLight record, so the app in front keeps the focus,
    /// where `WindowInputPolicy` allows it; elsewhere they are HID input.
    static func input(
        bridge: MirroringBridge, pasteVerifier: (any ScreenDescribing)? = nil, launchPolicy: PermissionPolicy?
    ) -> InputSimulation {
        InputSimulation(bridge: bridge, cursorMode: profile.cursorMode,
                        pasteVerifier: pasteVerifier,
                        windowPoster: WindowInputPolicy.livePoster,
                        macLauncher: macLauncher(for: bridge),
                        launchPolicy: launchPolicy)
    }

    /// The bundle of Apple's iPhone Mirroring app.
    static let realMirroringBundleID = "com.apple.ScreenContinuity"

    /// Mac Spotlight opens apps on the iPhone that the real iPhone Mirroring
    /// shows; a stand-in app (FakeMirroring) has no such iPhone behind it.
    static func macLauncher(for bridge: MirroringBridge,
                            enabled: Bool = EnvConfig.macSpotlightLaunch) -> (any MacAppLaunching)? {
        guard enabled,
              bridge.bundleIdentifier == realMirroringBundleID else { return nil }
        return MacSpotlightLauncher()
    }

    /// Build a fully-wired TargetContext for iPhone Mirroring.
    static func build(config: TargetConfig?, name: String = "iphone", launchPolicy: PermissionPolicy?) -> TargetContext {
        let bridge = MirroringBridge(targetName: name, bundleID: config?.bundleID)
        let capture = ScreenCapture(bridge: bridge)
        let describers = TargetAssembly.describers(
            bridge: bridge, capture: capture,
            isMobile: profile.coordinateSystem == .mobile
        )
        return TargetContext(
            name: name,
            bundleID: config?.bundleID,
            profile: profile,
            bridge: bridge,
            input: CallerInput(wrapping: PausableInput(wrapping: FocusObservingInput(
                wrapping: input(bridge: bridge, pasteVerifier: describers.ocr, launchPolicy: launchPolicy),
                bridge: bridge)), bridge: bridge, describer: describers.ocr, front: bridge.front),
            capture: capture,
            describer: describers.describer,
            ocrDescriber: describers.ocr,
            recorder: ScreenRecorder(bridge: bridge),
            backtracker: OCRChevronBacktracker(),
            lifecycle: MirroringAppLifecycle()
        )
    }
}
