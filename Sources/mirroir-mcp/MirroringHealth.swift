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
// ABOUTME: The check_health report and the status line, built from one read of the target's window state.
// ABOUTME: The state, window size and session block are read once; check_health and status phrase the same reading.

import Foundation
import HelperLib

/// The target's window state, with what each state's report names: the
/// window when connected, the interstitial or hidden app when one blocks input.
struct MirroringStateReading {
    let state: WindowState
    let info: WindowInfo?
    let block: SessionBlock?

    /// Read `bridge` once: the window only when connected, the session block
    /// only in the states whose report names it.
    static func read(_ bridge: any WindowBridging) -> MirroringStateReading {
        let state = bridge.getState()
        let info = state == .connected ? bridge.getWindowInfo() : nil
        let block: SessionBlock?
        switch state {
        case .connected, .paused, .notRunning: block = (bridge as? MenuActionCapable)?.sessionBlock()
        case .noWindow, .minimized: block = nil
        }
        return MirroringStateReading(state: state, info: info, block: block)
    }

    /// How the status line of a connected, usable phone starts.
    static let connectedPrefix = "Connected"
    /// What the status line adds when the connected app is hidden.
    static let hiddenNote = "Its app is hidden, so input will not reach it."

    /// The advice for a paused session: the interstitial's words when they could be read.
    private var pausedAdvice: String {
        block.map { "the window says \($0.said). \($0.move.advice)" }
            ?? "clear the interruption in its window, then retry."
    }

    /// The check_health line for target `name`, and whether it passes.
    func healthLine(name: String) -> (line: String, ok: Bool) {
        switch state {
        case .connected:
            let size = info.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "unknown"
            if let block {
                return ("[WARN] '\(name)' connected (window: \(size)), but its app is "
                    + "hidden. \(block.move.advice)", false)
            }
            return ("[ok] '\(name)' connected (window: \(size))", true)
        case .paused:
            return ("[WARN] '\(name)' is paused: " + pausedAdvice, false)
        case .noWindow:
            return ("[FAIL] '\(name)' running but no window found", false)
        case .minimized:
            return ("[FAIL] '\(name)' window is minimized: bring it back from the Dock", false)
        case .notRunning:
            return ("[FAIL] '\(name)' not running", false)
        }
    }

    /// The status tool's first line for target `name`.
    func statusLine(name: String) -> String {
        switch state {
        case .connected:
            let sizeDesc = info.map { "\(Int($0.size.width))x\(Int($0.size.height)) pt" } ?? "unknown"
            let posDesc = info.map { "pos=(\(Int($0.position.x)),\(Int($0.position.y)))" } ?? "pos=unknown"
            let orientDesc = info?.orientation.rawValue ?? "unknown"
            let hiddenNote = block.map {
                ". \(Self.hiddenNote) \($0.move.advice)"
            } ?? ""
            return "\(Self.connectedPrefix) — mirroring active (window: \(sizeDesc), \(posDesc), "
                + "\(orientDesc))\(hiddenNote)"
        case .paused:
            return "Paused — " + pausedAdvice
        case .notRunning:
            let quitNote = block.map { " \($0.move.advice)" } ?? ""
            return "Not running — '\(name)' is not open.\(quitNote)"
        case .noWindow:
            return "No window — app is running but no mirroring window found"
        case .minimized:
            return "Window minimized — '\(name)' is running with its window in the "
                + "Dock. Bring the window back, then retry."
        }
    }
}

/// The reports of the `check_health` and `status` tools.
enum MirroringHealth {

    /// The `check_health` report for `ctx`: the target process, its window
    /// state, capture, text recognition, the input grants, the keyboard
    /// layouts and any update notice, under a one-line summary.
    static func checkHealth(
        ctx: TargetContext,
        updateNotice: () -> String?,
        inputGrants: () -> [DoctorCheck],
        makeTextRecognizer: () -> any TextRecognizing
    ) -> String {
        let bridge = ctx.bridge
        var checks: [String] = []
        var allOk = true

        // 1. Target process
        if bridge.findProcess() != nil {
            checks.append("[ok] '\(ctx.name)' process is running")
        } else {
            checks.append("[FAIL] '\(ctx.name)' process is not running")
            allOk = false
        }

        // 2. Window state
        let window = MirroringStateReading.read(bridge).healthLine(name: ctx.name)
        checks.append(window.line)
        if !window.ok { allOk = false }

        // 3. Screen capture (with latency measurement)
        let captureStart = DispatchTime.now()
        let screenshot = ctx.capture.captureBase64()
        let captureMs = Int(
            (DispatchTime.now().uptimeNanoseconds - captureStart.uptimeNanoseconds)
            / 1_000_000)
        checks.append(CaptureHealthLine.line(
            captureMs: captureMs, captured: screenshot != nil,
            miss: screenshot == nil ? CaptureStats.shared.lastMiss() : nil,
            screenRecordingGranted: CaptureHealthLine.screenRecordingGranted(),
            grantee: HostApp.current))
        if screenshot == nil { allOk = false }

        // 4. Text recognition, against known text rather than the
        // screen — a blank screen and a dead engine both read as zero
        // elements, so only a probe we drew ourselves tells them apart.
        let readingBefore = VisionReadReport.shared.latest
        switch TextRecognitionSelfTest.run(using: makeTextRecognizer()) {
        case .passed(let ms):
            checks.append("[ok] Text recognition working (\(ms) ms)")
            if let reading = VisionReadReport.shared.reading(after: readingBefore),
               let fallback = reading.fallback {
                checks.append("[WARN] Text recognition read in a fresh process at the "
                    + "\(reading.level.rawValue) level: \(fallback)")
            }
        case .failed(let reason):
            checks.append("[FAIL] Text recognition failed — \(reason)")
            allOk = false
        }

        // 5. Accessibility and event posting: without either, input
        // is sent and silently dropped.
        for grant in inputGrants() {
            checks.append(InputGrantCheck.healthLine(grant))
            if grant.status == .failed { allOk = false }
        }

        // 6. Keyboard layouts: a name macOS does not know is left out,
        // and typing then uses another layout's keys.
        for name in KeyboardLayoutSet.unknownNames() {
            checks.append("[FAIL] keyboardLayout '\(name)' is not a macOS keyboard layout, so "
                + "typing ignores it. Run `mirroir-mcp configure`, or set the layout's "
                + "source ID name (e.g. SwissGerman) in ~/.mirroir-mcp/settings.json")
            allOk = false
        }

        if let notice = updateNotice() {
            checks.append("[WARN] \(notice)")
        }

        let summary = allOk ? "All checks passed" : "Issues detected"
        return "\(summary)\n\n" + checks.joined(separator: "\n")
    }

    /// The `status` report for `ctx`: the window state, then the owner's
    /// pause, the text recognizer's warm-up and any update notice.
    static func status(ctx: TargetContext, updateNotice: () -> String?) -> String {
        let mirroringStatus = MirroringStateReading.read(ctx.bridge).statusLine(name: ctx.name)
        let notes = [OwnerPause.current().map(OwnerPause.statusLine),
                     TextRecognitionWarmUp.shared.statusLine()
                        ?? fallbackStatusLine(gate: .shared, report: .shared),
                     updateNotice()].compactMap { $0 }
        return ([mirroringStatus] + notes).joined(separator: "\n\n")
    }

    /// The status line while reads fall back to the fast level behind a read
    /// that is still running (a model compile, or a stuck compiler service).
    static func fallbackStatusLine(gate: VisionReadGate, report: VisionReadReport) -> String? {
        guard gate.isBusy, let fallback = report.latest?.fallback else { return nil }
        return "Vision is still busy with an earlier read (\(fallback)): screen reads use the fast "
            + "level, in a fresh process, until it ends."
    }
}
