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
// ABOUTME: The owner's record of what agents did: one JSON line per tool call in ~/.mirroir-mcp/activity/<day>.jsonl.
// ABOUTME: Names, outcome and duration only — never an argument's value or anything read off the screen.

import Darwin
import Foundation
import HelperLib
import os

/// An append-only log of tool calls, one file per local day, so the phone's
/// owner can answer "what did the agent do, and when". A line holds the time,
/// the tool, who called it, the names of the arguments it was given (never their
/// values: those carry typed text, URLs and points), whether it succeeded, how
/// long it took, and the server process that served it. Several servers append to the same day's file, so each line is
/// one `O_APPEND` write. Files older than the retention are deleted when a
/// process first writes on a new day.
enum ActivityLog {

    /// One recorded call.
    struct Entry: Codable, Equatable {
        /// When the call ended, ISO 8601 with the local offset.
        let at: String
        let tool: String
        /// Who called it: `ToolCaller.activityName`.
        let by: String
        /// The argument names, sorted. A `target` the call named shows here as
        /// a name only, like every other argument.
        let arguments: [String]
        /// `ok`, `error` (the tool answered with an error, a refusal included)
        /// or `rejected` (the request itself was refused: unknown tool, bad params).
        let outcome: String
        let durationMs: Int
        let pid: Int32
    }

    /// The directory the day files live in.
    static var directory: String { PermissionPolicy.globalConfigDir + "/activity" }

    /// The day the last pruning ran in this process, so it runs once a day.
    private static let prunedDay = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// The entry for a finished call to `tool` by `caller` whose request carried
    /// `arguments` and whose response was `response`.
    static func entry(
        tool: String, arguments: [String: JSONValue], response: JSONRPCResponse?,
        durationMs: Int, now: Date, by caller: ToolCaller, pid: Int32 = getpid()
    ) -> Entry {
        let outcome: String
        if response?.error != nil {
            outcome = "rejected"
        } else if case .object(let fields)? = response?.result, case .bool(true)? = fields["isError"] {
            outcome = "error"
        } else {
            outcome = "ok"
        }
        return Entry(at: timestamp(now), tool: tool, by: caller.activityName, arguments: arguments.keys.sorted(),
                     outcome: outcome, durationMs: durationMs, pid: pid)
    }

    /// Append `entry` to its day's file in `directory`, pruning old days first
    /// when this is the process's first write of the day. Failures are only
    /// reported to the debug log: the log must never fail a tool call.
    static func append(_ entry: Entry, now: Date, directory: String = directory,
                       retentionDays: Int = EnvConfig.activityLogRetentionDays) {
        let day = dayName(now)
        let shouldPrune = prunedDay.withLock { last -> Bool in
            guard last != day else { return false }
            last = day
            return true
        }
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            if shouldPrune { prune(directory: directory, keepingDays: retentionDays, now: now) }
            var line = try JSONEncoder.sorted.encode(entry)
            line.append(UInt8(ascii: "\n"))
            try appendLine(line, to: directory + "/" + day + ".jsonl")
        } catch {
            DebugLog.log("activity", "activity log not written: \(error.localizedDescription)")
        }
    }

    /// Delete the day files in `directory` older than `keepingDays` days
    /// before `now`. Files whose name is not a day are left alone.
    static func prune(directory: String, keepingDays: Int, now: Date) {
        guard keepingDays >= 1,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory),
              let cutoff = Calendar.current.date(byAdding: .day, value: -keepingDays, to: now) else { return }
        let oldest = dayName(cutoff)
        for name in names where name.hasSuffix(".jsonl") {
            let day = String(name.dropLast(".jsonl".count))
            guard dayFormatter().date(from: day) != nil, day < oldest else { continue }
            try? FileManager.default.removeItem(atPath: directory + "/" + name)
        }
    }

    /// The day file's name for `date`, in local time: `2026-11-27`.
    static func dayName(_ date: Date) -> String { dayFormatter().string(from: date) }

    private static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    /// One `O_APPEND` write of `line`, so lines from several processes never interleave.
    private static func appendLine(_ line: Data, to path: String) throws {
        let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        let written = line.withUnsafeBytes { write(descriptor, $0.baseAddress, line.count) }
        guard written == line.count else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

private extension JSONEncoder {
    /// Keys in a fixed order, so lines read the same from every process.
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
