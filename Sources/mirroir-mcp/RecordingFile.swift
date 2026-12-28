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
// ABOUTME: Decides where a screen recording is written and how long it may run.
// ABOUTME: A caller names a file only inside mirroir's recordings folder, never a path, and never one that exists.

import Foundation

/// Where `start_recording` writes and for how long. A caller chooses at most a
/// bare file name: the folder is mirroir's own, so a recording can never land
/// on, or replace, a file elsewhere on the Mac.
enum RecordingFile {

    /// The folder recordings are written to, inside the user's private temporary directory.
    static let folderName = "mirroir-recordings"

    /// The extension screencapture's video files carry.
    static let fileExtension = ".mov"

    /// The longest a recording runs, in seconds; also the default.
    static let maxSeconds = 600

    /// The folder recordings are written to.
    static var defaultFolder: String {
        NSTemporaryDirectory() + folderName
    }

    /// The path a recording named `fileName` takes in `folder`, or the reason
    /// the name is refused: it must be a bare `.mov` file name that does not
    /// exist yet. Without a name, a timestamped one is generated.
    static func path(named fileName: String?, in folder: String,
                     now: Date = Date()) -> Result<String, RecordingFileRefusal> {
        let name = fileName ?? generatedName(at: now)
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix("."),
              name.hasSuffix(fileExtension), name.count > fileExtension.count else {
            return .failure(RecordingFileRefusal(message:
                "file_name must be a bare file name ending in \(fileExtension), such as demo.mov; "
                + "recordings are always written to \(folder)."))
        }
        let path = folder + "/" + name
        if FileManager.default.fileExists(atPath: path) {
            return .failure(RecordingFileRefusal(message:
                "A recording named \(name) already exists; choose another file_name. A recording never replaces a file."))
        }
        return .success(path)
    }

    /// The seconds a recording may run, or the reason `seconds` is refused.
    static func duration(_ seconds: Int?) -> Result<Int, RecordingFileRefusal> {
        let value = seconds ?? maxSeconds
        guard value >= 1, value <= maxSeconds else {
            return .failure(RecordingFileRefusal(message:
                "max_seconds must be between 1 and \(maxSeconds)."))
        }
        return .success(value)
    }

    /// A file name from the time the recording starts, with a part no other
    /// client can guess.
    static func generatedName(at date: Date) -> String {
        let timestamp = ISO8601DateFormatter().string(from: date)
            .replacingOccurrences(of: ":", with: "-")
        return "mirroir-recording-\(timestamp)-\(UUID().uuidString.prefix(8))\(fileExtension)"
    }
}

/// Why a recording's file name or length was refused.
struct RecordingFileRefusal: Error, Equatable {
    let message: String
}
