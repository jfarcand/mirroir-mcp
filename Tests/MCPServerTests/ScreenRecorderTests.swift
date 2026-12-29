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
// ABOUTME: Tests for ScreenRecorder's lifecycle with a real child process in place of screencapture.
// ABOUTME: Covers early ends, stops, the time limit, refused file names, and the display-awake hold.

import Foundation
import os
import XCTest
@testable import mirroir_mcp

/// Counts the display-awake assertions a recording takes, without IOKit.
private final class RecorderAsserter: DisplayAwakeAsserting, @unchecked Sendable {
    let taken = OSAllocatedUnfairLock(initialState: 0)
    let released = OSAllocatedUnfairLock(initialState: 0)
    func assertAwake(reason: String) -> UInt32? { taken.withLock { $0 += 1; return UInt32($0) } }
    func release(_ assertion: UInt32) { released.withLock { $0 += 1 } }
}

final class ScreenRecorderTests: XCTestCase {

    private var directory = ""
    private let videoName = "video.mov"
    private var video: String { directory + "/" + videoName }
    private let asserter = RecorderAsserter()

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "recorder-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(atPath: directory)
    }

    /// A stand-in for screencapture: writes the file, then runs `script`.
    private func recorder(_ script: String, stopGrace: ScreenRecorder.StopGrace = .standard) -> ScreenRecorder {
        ScreenRecorder(
            bridge: StubBridge(), displayAwake: DisplayAwake(asserter: asserter, enabled: { true }),
            command: { _, path in
                (URL(fileURLWithPath: "/bin/sh"), ["-c", "echo frames > \"$0\"; " + script, path])
            },
            folder: directory, stopGrace: stopGrace)
    }

    private func waitUntil(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline { usleep(50_000) }
    }

    /// The process outlives the start check, then exits on its own, the way
    /// screencapture did around display sleep.
    func testARecordingThatEndedOnItsOwnStillReturnsItsFile() {
        // Outlives the start check (earlyFailureDetectUs, 0.5 s) with room to spare on CI.
        let recorder = recorder("sleep 2")
        XCTAssertNil(recorder.startRecording(fileName: videoName))
        waitUntil { !recorder.isRecording }
        waitUntil { asserter.released.withLock { $0 } == 1 }
        XCTAssertEqual(asserter.released.withLock { $0 }, 1, "the display is let sleep once it ended")

        let refused = recorder.startRecording(fileName: "next.mov")
        XCTAssertTrue(refused?.contains("ended on its own") ?? false, refused ?? "")
        XCTAssertTrue(refused?.contains(video) ?? false, refused ?? "")

        let stop = recorder.stopRecording()
        XCTAssertEqual(stop.filePath, video)
        XCTAssertNil(stop.error)
        XCTAssertTrue(stop.endedEarly?.contains("exit status 0") ?? false, stop.endedEarly ?? "")
        XCTAssertEqual(recorder.stopRecording().error, "No recording in progress", "collected once")
    }

    func testAStoppedRecordingReturnsItsFileAndReleasesTheDisplay() {
        let recorder = recorder("trap 'exit 2' INT; while :; do sleep 0.1; done")
        XCTAssertNil(recorder.startRecording(fileName: videoName))
        XCTAssertTrue(recorder.isRecording)
        XCTAssertEqual(asserter.taken.withLock { $0 }, 1)

        let stop = recorder.stopRecording()
        XCTAssertEqual(stop.filePath, video)
        XCTAssertNil(stop.endedEarly)
        waitUntil { asserter.released.withLock { $0 } == 1 }
        XCTAssertEqual(asserter.released.withLock { $0 }, 1)
        XCTAssertNil(recorder.startRecording(fileName: "again.mov"), "a collected one can restart")
        _ = recorder.stopRecording()
    }

    /// GitHub #85: screencapture -v stops on any byte or EOF on its stdin. It
    /// inherited the server's stdin, which is /dev/null under launchd (it
    /// ended at once) and the JSON-RPC stream on stdio (it ate the next
    /// request). The stand-in ends the same way.
    func testARecordingIsNotEndedByTheServersStdin() {
        let recorder = recorder(
            "exec /usr/bin/perl -e '$SIG{INT} = sub { exit 2 }; sysread(STDIN, my $byte, 1); exit 0'")
        XCTAssertNil(recorder.startRecording(fileName: videoName))
        usleep(1_500_000)
        XCTAssertTrue(recorder.isRecording, "stdin stays open until stop_recording")
        let stop = recorder.stopRecording()
        XCTAssertEqual(stop.filePath, video)
        XCTAssertNil(stop.endedEarly, stop.endedEarly ?? "")
    }

    private let window = WindowInfo(
        windowID: 134_183, position: CGPoint(x: 1603, y: -1200), size: CGSize(width: 440, height: 970), pid: 1)

    func testMacOS26RecordsTheWindowByID() {
        let (_, arguments) = ScreenRecorder.screencapture(window: window, path: "/tmp/x.mov", macOSMajor: 26)
        XCTAssertEqual(arguments, ["-v", "-x", "-l", "134183", "-o", "/tmp/x.mov"])
    }

    /// GitHub #85, macOS 15.7: -l with -v recorded the main display; -R with
    /// the window's frame recorded the window, on a display above the main one.
    func testOlderMacOSRecordsTheWindowsFrame() {
        let (_, arguments) = ScreenRecorder.screencapture(window: window, path: "/tmp/x.mov", macOSMajor: 15)
        XCTAssertEqual(arguments, ["-v", "-x", "-R", "1603,-1200,440,970", "/tmp/x.mov"])
    }

    /// A recording the caller never stops ends at its limit and still returns its file.
    func testARecordingStopsAtItsLimit() {
        let recorder = recorder("trap 'exit 2' INT; while :; do sleep 0.1; done")
        XCTAssertNil(recorder.startRecording(fileName: videoName, maxSeconds: 1))
        waitUntil { !recorder.isRecording }
        XCTAssertFalse(recorder.isRecording, "the limit interrupted it")
        let stop = recorder.stopRecording()
        XCTAssertEqual(stop.filePath, video)
        XCTAssertNil(stop.error)
        XCTAssertEqual(stop.endedEarly, "the recording reached its 1-second limit")
    }

    /// screencapture can ignore SIGINT; the stop then ends it instead of waiting forever.
    func testAStopEndsAProcessThatIgnoresTheInterrupt() {
        let grace = ScreenRecorder.StopGrace(interrupt: 0.5, terminate: 0.5)
        for signals in ["INT", "INT TERM"] {
            let recorder = recorder("trap '' \(signals); while :; do sleep 0.1; done", stopGrace: grace)
            XCTAssertNil(recorder.startRecording(fileName: signals.replacingOccurrences(of: " ", with: "-") + ".mov"))
            let asked = Date()
            let stop = recorder.stopRecording()
            XCTAssertLessThan(Date().timeIntervalSince(asked), 5, signals)
            XCTAssertNil(stop.filePath, signals)
            XCTAssertTrue(stop.error?.contains("did not stop when asked") ?? false, stop.error ?? "no error")
            XCTAssertFalse(recorder.isRecording, signals)
        }
        waitUntil { asserter.released.withLock { $0 } == 2 }
        XCTAssertEqual(asserter.released.withLock { $0 }, 2, "the display is let sleep")
    }

    /// The limit ends such a process too, and the stop that follows says so.
    func testTheLimitEndsAProcessThatIgnoresTheInterrupt() {
        let recorder = recorder("trap '' INT; while :; do sleep 0.1; done",
                                stopGrace: ScreenRecorder.StopGrace(interrupt: 0.5, terminate: 0.5))
        XCTAssertNil(recorder.startRecording(fileName: videoName, maxSeconds: 1))
        waitUntil { !recorder.isRecording }
        XCTAssertFalse(recorder.isRecording)
        XCTAssertTrue(recorder.stopRecording().error?.contains("did not stop when asked") ?? false)
        XCTAssertNil(recorder.startRecording(fileName: "again.mov"), "a new one can start")
        _ = recorder.stopRecording()
    }

    func testANameThatIsAPathIsRefusedBeforeRecording() {
        let recorder = recorder("trap 'exit 2' INT; while :; do sleep 0.1; done")
        for name in ["../escape.mov", "/tmp/x.mov", "sub/x.mov", ".hidden.mov", "x.mp4", ".mov", ""] {
            let error = recorder.startRecording(fileName: name)
            XCTAssertTrue(error?.contains("bare file name") ?? false, "\(name): \(error ?? "accepted")")
        }
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(asserter.taken.withLock { $0 }, 0, "nothing started")
    }

    func testAnExistingFileIsNeverReplaced() throws {
        try "keep".write(toFile: video, atomically: true, encoding: .utf8)
        let recorder = recorder("trap 'exit 2' INT; while :; do sleep 0.1; done")
        let error = recorder.startRecording(fileName: videoName)
        XCTAssertTrue(error?.contains("already exists") ?? false, error ?? "accepted")
        XCTAssertEqual(try String(contentsOfFile: video, encoding: .utf8), "keep")
    }

    func testTheLimitMustBeWithinTheMaximum() {
        XCTAssertEqual(try RecordingFile.duration(nil).get(), RecordingFile.maxSeconds)
        XCTAssertEqual(try RecordingFile.duration(30).get(), 30)
        for refused in [0, -5, RecordingFile.maxSeconds + 1] {
            guard case .failure(let refusal) = RecordingFile.duration(refused) else {
                return XCTFail("\(refused) accepted")
            }
            XCTAssertTrue(refusal.message.contains("max_seconds"))
        }
    }

    func testWithoutANameTheRecordingGetsATimestampedOneInTheFolder() throws {
        let path = try RecordingFile.path(named: nil, in: directory, now: Date(timeIntervalSince1970: 0)).get()
        XCTAssertTrue(path.hasPrefix(directory + "/mirroir-recording-1970-01-01T00-00-00Z-"), path)
        XCTAssertTrue(path.hasSuffix(".mov"), path)
    }

    func testAProcessThatDiesAtOnceIsAFailedStart() {
        let recorder = recorder("exit 1")
        let error = recorder.startRecording(fileName: videoName)
        XCTAssertTrue(error?.contains("failed to start (exit code 1)") ?? false, error ?? "")
        XCTAssertEqual(recorder.stopRecording().error, "No recording in progress")
        waitUntil { asserter.released.withLock { $0 } == 1 }
        XCTAssertEqual(asserter.released.withLock { $0 }, 1)
    }
}
