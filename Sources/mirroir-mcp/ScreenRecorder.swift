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
// ABOUTME: Records video of the iPhone Mirroring window using macOS screencapture CLI.
// ABOUTME: Manages start/stop, keeps the display awake meanwhile, and reports a recording that ended on its own.

import Foundation
import HelperLib
import os

/// Records the iPhone Mirroring window as a video file.
/// Uses the macOS `screencapture -v` command, which records until stopped via
/// SIGINT, or until its stdin delivers a byte or ends: it is given a pipe of
/// its own that stays open while it records, never the server's stdin (the
/// JSON-RPC stream on stdio, `/dev/null` under launchd).
///
/// screencapture can end on its own (measured once around display sleep).
/// The recorder then keeps the file's path, so `stopRecording` still returns
/// the partial video and says the recording ended early, and a new
/// `startRecording` refuses until that video was collected.
///
/// It can also ignore SIGINT (measured on macOS 27.2.1, intermittently, on a
/// window that had given it no frame yet). A stop therefore waits a bounded time
/// and then ends the process, so a recording never holds up the server.
///
/// Requires Screen Recording permission in System Preferences > Privacy & Security.
final class ScreenRecorder: Sendable {
    private let bridge: any WindowBridging
    private let displayAwake: DisplayAwake
    private let command: @Sendable (_ window: WindowInfo, _ path: String) -> (URL, [String])
    private let stopGrace: StopGrace
    /// The folder every recording is written to.
    let folder: String

    /// The newest macOS on which `screencapture -v -l <windowID>` was measured
    /// to record only the window (macOS 26.5: 860x1884 for a 430x942 window).
    /// On macOS 15.7 it records the main display, so older versions record
    /// the window's frame with `-R` instead, which also shows whatever covers it.
    static let windowRecordingMacOSMajor = 26

    /// The screencapture command that records `window` into `path`.
    static func screencapture(
        window: WindowInfo, path: String,
        macOSMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) -> (URL, [String]) {
        let target: [String]
        if macOSMajor >= windowRecordingMacOSMajor {
            target = ["-l", String(window.windowID), "-o"]
        } else {
            let frame = [window.position.x, window.position.y, window.size.width, window.size.height]
            target = ["-R", frame.map { String(Int($0.rounded())) }.joined(separator: ",")]
        }
        return (URL(fileURLWithPath: "/usr/sbin/screencapture"), ["-v", "-x"] + target + [path])
    }

    /// screencapture's exit status when SIGINT stops it, as `stopRecording` does.
    static let interruptedStatus: Int32 = 2

    /// How long a stop waits for screencapture before each harder signal.
    struct StopGrace: Sendable {
        /// Seconds SIGINT gets, which include writing the end of the video
        /// (about a second for a 10-minute one).
        let interrupt: TimeInterval
        /// Seconds SIGTERM gets before SIGKILL.
        let terminate: TimeInterval

        static let standard = StopGrace(interrupt: 10, terminate: 2)
    }

    /// Mutable recording state protected by an unfair lock.
    /// Uses @unchecked Sendable because Process is not Sendable but access
    /// is serialized through OSAllocatedUnfairLock.
    private struct RecordingState: @unchecked Sendable {
        var process: Process?
        /// screencapture's stdin, held open while it records.
        var input: Pipe?
        var path: String?
        /// Set by `stopRecording` before it interrupts, so the end it causes
        /// is not taken for an early one.
        var stopping = false
        /// When the process ended without being asked to.
        var endedEarlyAt: Date?
        /// The seconds the recording may run before the recorder stops it.
        var limitSeconds = 0
        /// Set when the recorder stopped the recording at its limit.
        var limitReached = false
        /// Set when the process ignored SIGINT and had to be ended.
        var forced = false
    }
    private let state = OSAllocatedUnfairLock(initialState: RecordingState())

    /// - Parameters:
    ///   - displayAwake: kept entered while a recording runs.
    ///   - command: the program and arguments that record a window into a file.
    ///   - folder: where recordings are written; callers name only the file.
    ///   - stopGrace: how long a stop waits before each harder signal.
    init(bridge: any WindowBridging, displayAwake: DisplayAwake = .shared,
         command: @escaping @Sendable (WindowInfo, String) -> (URL, [String]) = {
             ScreenRecorder.screencapture(window: $0, path: $1)
         },
         folder: String = RecordingFile.defaultFolder,
         stopGrace: StopGrace = .standard) {
        self.bridge = bridge
        self.displayAwake = displayAwake
        self.command = command
        self.folder = folder
        self.stopGrace = stopGrace
    }

    /// Whether a recording is currently in progress.
    var isRecording: Bool {
        return state.withLock { $0.process?.isRunning ?? false }
    }

    /// Start recording the mirroring window into `fileName` (a bare `.mov`
    /// name in `folder`, generated when nil) for at most `maxSeconds`.
    /// Returns nil on success, or an error message on failure.
    func startRecording(fileName: String? = nil, maxSeconds: Int = RecordingFile.maxSeconds) -> String? {
        let (running, uncollected) = state.withLock { ($0.process?.isRunning ?? false, $0.path) }
        if running {
            return "Recording already in progress. Stop the current recording first."
        }
        if let uncollected {
            return "The previous recording ended on its own and was not collected; its video is at "
                + "\(uncollected). Call stop_recording to collect it, then start again."
        }

        guard let info = bridge.getWindowInfo(), info.windowID != 0 else {
            return "Target window not found"
        }

        let path: String
        do {
            try FileManager.default.createDirectory(
                atPath: folder, withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: PrivateFile.directoryMode)])
        } catch {
            return "Cannot create the recordings folder \(folder): \(error.localizedDescription)"
        }
        switch RecordingFile.path(named: fileName, in: folder) {
        case .success(let chosen): path = chosen
        case .failure(let refusal): return refusal.message
        }
        let (executable, arguments) = command(info, path)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let input = Pipe()
        process.standardInput = input

        // Suppress stdout/stderr from screencapture
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        displayAwake.enter(reason: "mirroir-mcp start_recording")
        process.terminationHandler = { [state, displayAwake] ended in
            state.withLock { current in
                guard current.process === ended, !current.stopping, !current.limitReached else { return }
                current.endedEarlyAt = Date()
            }
            DebugLog.persist("recording", "screencapture exited with status \(ended.terminationStatus)")
            displayAwake.leave()
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            displayAwake.leave()
            return "Failed to start recording: \(error.localizedDescription)"
        }

        state.withLock {
            $0 = RecordingState(process: process, input: input, path: path, limitSeconds: maxSeconds)
        }

        // Verify the process actually started (Screen Recording permission may block it)
        usleep(EnvConfig.earlyFailureDetectUs)
        guard process.isRunning else {
            state.withLock { $0 = RecordingState() }
            let status = process.terminationStatus
            return "Recording failed to start (exit code \(status)). "
                + "Check Screen Recording permission in System Preferences > Privacy & Security."
        }
        stopAtLimit(process, after: maxSeconds)
        return nil
    }

    /// Interrupts `process` once it has recorded for `seconds`, unless it was
    /// stopped or replaced before then.
    private func stopAtLimit(_ process: Process, after seconds: Int) {
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(seconds)) { [self] in
            let reached = state.withLock { current -> Bool in
                guard current.process === process, process.isRunning, !current.stopping else { return false }
                current.limitReached = true
                return true
            }
            if reached { end(process) }
        }
    }

    /// Ends `process`: SIGINT, the way screencapture is asked to finish its
    /// file (same as Ctrl+C), then SIGTERM and SIGKILL when it is still running
    /// after `stopGrace`. Returns once it has exited.
    private func end(_ process: Process) {
        process.interrupt()
        if Self.exits(process, within: stopGrace.interrupt) { return }
        state.withLock { if $0.process === process { $0.forced = true } }
        DebugLog.persist("recording", "screencapture ignored SIGINT for \(Int(stopGrace.interrupt))s; ending it")
        process.terminate()
        if Self.exits(process, within: stopGrace.terminate) { return }
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
    }

    /// Whether `process` exits within `seconds`.
    private static func exits(_ process: Process, within seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning {
            guard Date() < deadline else { return false }
            usleep(EnvConfig.processPollUs)
        }
        return true
    }

    /// Stop the current recording and return the recorded file. A recording
    /// that already ended on its own still returns its file, with `endedEarly`
    /// saying so.
    func stopRecording() -> RecordingStop {
        let (process, path) = state.withLock { s -> (Process?, String?) in
            if s.process?.isRunning == true { s.stopping = true }
            return (s.process, s.path)
        }

        guard let process, let path else {
            return RecordingStop(filePath: nil, error: "No recording in progress")
        }

        var endedEarly: String?
        if process.isRunning {
            end(process)
        } else if let limit = state.withLock({ $0.limitReached ? $0.limitSeconds : nil }) {
            process.waitUntilExit()
            endedEarly = "the recording reached its \(limit)-second limit"
        } else {
            process.waitUntilExit()
            let at = state.withLock { $0.endedEarlyAt }
            let when = at.map { " at " + ISO8601DateFormatter().string(from: $0) } ?? ""
            endedEarly = "the recording had already ended on its own\(when) "
                + "(screencapture exit status \(process.terminationStatus)), before stop_recording; "
                + "display sleep or a locked Mac can end it"
        }

        let forced = state.withLock { current in
            defer { current = RecordingState() }
            return current.forced
        }
        if forced {
            return RecordingStop(filePath: nil, error: "The recording did not stop when asked and was ended, so its "
                + "video was not finished: \(path) is missing or cannot be played. This happens when the screen "
                + "gave the recorder no picture, for example while iPhone Mirroring is paused.")
        }

        let status = process.terminationStatus
        let exists = FileManager.default.fileExists(atPath: path)
        if endedEarly == nil, status != 0, status != Self.interruptedStatus {
            return RecordingStop(filePath: nil, error: "Recording stopped with error (exit code \(status))")
        }
        guard exists else {
            let error = endedEarly.map { "No video was saved: \($0)." }
                ?? "Recording file not found at expected path"
            return RecordingStop(filePath: nil, error: error)
        }
        return RecordingStop(filePath: path, error: nil, endedEarly: endedEarly)
    }
}
