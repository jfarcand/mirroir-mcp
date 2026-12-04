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
// ABOUTME: Registers info-related MCP tools: get_orientation, status.
// ABOUTME: Each tool maps MCP JSON-RPC calls to the bridge for querying mirroring state.

import Foundation
import HelperLib

extension MirroirMCP {
    /// `updateNotice` says when a newer release is published (nil when current):
    /// `UpdateCheck.liveNotice` in the server, a fixed answer in tests.
    /// `inputGrants` reports the grants input needs: `InputGrantCheck.live` in
    /// the server, fixed checks in tests, which run without the Mac's grants.
    /// `makeTextRecognizer` builds the engine check_health's self-test reads its
    /// probe with: `buildTextRecognizer` in the server, a stub in tests, which
    /// would otherwise load Apple Vision's model in every test process.
    static func registerInfoTools(
        server: MCPServer,
        registry: TargetRegistry,
        updateNotice: @escaping @Sendable () -> String?,
        inputGrants: @escaping @Sendable () -> [DoctorCheck],
        makeTextRecognizer: @escaping @Sendable () -> any TextRecognizing
    ) {
        // get_orientation — report device orientation
        server.registerTool(MCPToolDefinition(
            name: "get_orientation",
            description: """
                Get the current device orientation of the mirrored iPhone. \
                Returns "portrait" or "landscape" based on the mirroring \
                window dimensions. Useful for adapting touch coordinates \
                and understanding the current screen layout.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                let bridge = ctx.bridge

                // One live read: orientation and size come from the same
                // window snapshot, so a rotation between two reads cannot
                // pair one orientation with the other orientation's size.
                guard let info = bridge.getWindowInfo() else {
                    return .error(
                        "Cannot determine orientation. Is target '\(ctx.name)' running?")
                }
                let sizeDesc = "\(Int(info.size.width))x\(Int(info.size.height))"

                return .text(
                    "Orientation: \(info.orientation.rawValue) (window: \(sizeDesc))")
            }
        ))

        // check_health — single diagnostic tool for setup debugging
        server.registerTool(MCPToolDefinition(
            name: "check_health",
            description: """
                Run a comprehensive health check of the iPhone Mirroring setup. \
                Checks mirroring window state, screen capture availability, \
                the Accessibility and event-posting grants input needs, and \
                the keyboardLayout setting. \
                Use this to diagnose setup issues in a single call.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                let bridge = ctx.bridge
                let capture = ctx.capture

                var checks: [String] = []
                var allOk = true

                // 1. Target process
                let process = bridge.findProcess()
                if process != nil {
                    checks.append("[ok] '\(ctx.name)' process is running")
                } else {
                    checks.append("[FAIL] '\(ctx.name)' process is not running")
                    allOk = false
                }

                // 2. Window state
                let state = bridge.getState()
                switch state {
                case .connected:
                    let info = bridge.getWindowInfo()
                    let size = info.map {
                        "\(Int($0.size.width))x\(Int($0.size.height))"
                    } ?? "unknown"
                    if let block = (bridge as? MenuActionCapable)?.sessionBlock() {
                        checks.append("[WARN] '\(ctx.name)' connected (window: \(size)), but its app is "
                            + "hidden. \(block.move.advice)")
                        allOk = false
                    } else {
                        checks.append("[ok] '\(ctx.name)' connected (window: \(size))")
                    }
                case .paused:
                    let block = (bridge as? MenuActionCapable)?.sessionBlock()
                    checks.append("[WARN] '\(ctx.name)' is paused: "
                        + (block.map { "the window says \($0.said). \($0.move.advice)" }
                            ?? "clear the interruption in its window, then retry."))
                    allOk = false
                case .noWindow:
                    checks.append("[FAIL] '\(ctx.name)' running but no window found")
                    allOk = false
                case .minimized:
                    checks.append("[FAIL] '\(ctx.name)' window is minimized: bring it back from the Dock")
                    allOk = false
                case .notRunning:
                    checks.append("[FAIL] '\(ctx.name)' not running")
                    allOk = false
                }

                // 3. Screen capture (with latency measurement)
                let captureStart = DispatchTime.now()
                let screenshot = capture.captureBase64()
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
                switch TextRecognitionSelfTest.run(using: makeTextRecognizer()) {
                case .passed(let ms):
                    checks.append("[ok] Text recognition working (\(ms) ms)")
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
                let output = "\(summary)\n\n" + checks.joined(separator: "\n")
                return .text(output)
            }
        ))

        // status — get the current mirroring connection state
        server.registerTool(MCPToolDefinition(
            name: "status",
            description: """
                Get the current status of the iPhone Mirroring connection. \
                Returns whether the app is running, connected, paused, or has no window.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                let bridge = ctx.bridge

                let state = bridge.getState()
                let mirroringStatus: String
                switch state {
                case .connected:
                    let info = bridge.getWindowInfo()
                    let sizeDesc =
                        info.map { "\(Int($0.size.width))x\(Int($0.size.height)) pt" } ?? "unknown"
                    let posDesc =
                        info.map { "pos=(\(Int($0.position.x)),\(Int($0.position.y)))" } ?? "pos=unknown"
                    let orientDesc = info?.orientation.rawValue ?? "unknown"
                    let hiddenNote = (bridge as? MenuActionCapable)?.sessionBlock().map {
                        ". Its app is hidden, so input will not reach it. \($0.move.advice)"
                    } ?? ""
                    mirroringStatus = "Connected — mirroring active (window: \(sizeDesc), \(posDesc), "
                        + "\(orientDesc))\(hiddenNote)"
                case .paused:
                    let block = (bridge as? MenuActionCapable)?.sessionBlock()
                    mirroringStatus = "Paused — "
                        + (block.map { "the window says \($0.said). \($0.move.advice)" }
                            ?? "clear the interruption in its window, then retry.")
                case .notRunning:
                    let quitNote = (bridge as? MenuActionCapable)?.sessionBlock().map { " \($0.move.advice)" } ?? ""
                    mirroringStatus = "Not running — '\(ctx.name)' is not open.\(quitNote)"
                case .noWindow:
                    mirroringStatus = "No window — app is running but no mirroring window found"
                case .minimized:
                    mirroringStatus = "Window minimized — '\(ctx.name)' is running with its window in the "
                        + "Dock. Bring the window back, then retry."
                }

                let notes = [OwnerPause.current().map(OwnerPause.statusLine),
                             TextRecognitionWarmUp.shared.statusLine(), updateNotice()].compactMap { $0 }
                return .text(([mirroringStatus] + notes).joined(separator: "\n\n"))
            }
        ))
    }
}
