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
// ABOUTME: Whose recording runs on each target: only the caller that started one, or the owner, stops it and gets its file.
// ABOUTME: A recording that ended by itself is set aside for its caller, so it never holds the recorder against another.

import Foundation

/// Who is recording which target. A target has one recorder, since there is
/// one screen; this says whose recording it holds.
final class RecordingClaims: @unchecked Sendable {
    /// A recording set aside for the caller that made it.
    private struct Key: Hashable {
        let target: String
        let caller: ToolCaller
    }

    private let lock = NSLock()
    /// The caller whose recording each target's recorder holds, by target name.
    private var holders: [String: ToolCaller] = [:]
    /// Recordings that ended by themselves and gave their recorder up to
    /// another caller, waiting for `stop`.
    private var finished: [Key: RecordingStop] = [:]

    /// Start a recording of `target` for `caller`. Nil when it started, or why not.
    ///
    /// Another caller's recording that still runs refuses it, without saying
    /// whose or where its video is; one that already ended is set aside for
    /// that caller and makes room.
    func start(_ recorder: any ScreenRecording, target: String, caller: ToolCaller,
               fileName: String?, maxSeconds: Int) -> String? {
        lock.withLock {
            if finished[Key(target: target, caller: caller)] != nil {
                return "Your previous recording ended on its own and was not collected. "
                    + "Call stop_recording to collect it, then start again."
            }
            if let holder = holders[target], holder != caller {
                guard !recorder.isRecording else {
                    return "Another client is recording this screen. Its recording ends when that client or the "
                        + "Mac's owner stops it, or at its time limit; try again then."
                }
                finished[Key(target: target, caller: holder)] = recorder.stopRecording()
                holders[target] = nil
            }
            if let error = recorder.startRecording(fileName: fileName, maxSeconds: maxSeconds) { return error }
            holders[target] = caller
            return nil
        }
    }

    /// Stop `caller`'s recording of `target` and return it. The owner, whose
    /// Mac it is, also stops a client's, and collects one a client left behind.
    func stop(_ recorder: any ScreenRecording, target: String, caller: ToolCaller) -> RecordingStop {
        lock.withLock {
            if let own = finished.removeValue(forKey: Key(target: target, caller: caller)) { return own }
            if let holder = holders[target], holder != caller, caller != .owner {
                return RecordingStop(filePath: nil, error: "You have no recording in progress")
            }
            if caller == .owner, holders[target] == nil {
                if let left = finished.keys.first(where: { $0.target == target }),
                   let recording = finished.removeValue(forKey: left) {
                    return recording
                }
                let elsewhere = Set(holders.keys).union(finished.keys.map(\.target)).sorted()
                if !elsewhere.isEmpty {
                    return RecordingStop(filePath: nil, error: "No recording in progress on '\(target)'. "
                        + "There is one on: \(elsewhere.joined(separator: ", ")). Make it active with switch_target, then stop_recording.")
                }
            }
            holders[target] = nil
            return recorder.stopRecording()
        }
    }
}
