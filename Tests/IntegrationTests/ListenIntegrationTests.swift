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
// ABOUTME: End-to-end listen against FakeMirroring: the app speaks, ScreenCaptureKit records it, the Mac transcribes it.
// ABOUTME: Real capture and real transcription; before macOS 26 the transcriber's refusal is checked instead.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class ListenIntegrationTests: XCTestCase {

    private var bridge: MirroringBridge!

    /// What FakeMirroring is asked to say, and the words the transcript must hold.
    private let sentence = "Brown the chicken for five minutes, then add the green onions and the sauce."
    private let expectedWords = ["the chicken", "minutes", "green onion"]

    override func setUpWithError() throws {
        try super.setUpWithError()
        try IntegrationTestHelper.ensureFakeMirroringRunning()
        bridge = MirroringBridge(bundleID: IntegrationTestHelper.fakeBundleID)
    }

    /// Ask FakeMirroring to speak, from its own process, as a reel plays its sound.
    private func speak() {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.jfarcand.FakeMirroring.speak"), object: nil,
            userInfo: ["text": sentence], deliverImmediately: true)
    }

    func testTheSoundTheAppPlaysIsRecorded() throws {
        let pid = try XCTUnwrap(bridge.findProcess()?.processIdentifier, "FakeMirroring is not running")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("listen-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: file) }
        speak()
        let reply = ScreenCaptureKitAudio().captureAudio(
            pid: pid, seconds: 4, stopRule: .fromSettings, to: file)
        guard case .recorded(let peak, _, _) = reply else { return XCTFail("expected a recording, got \(reply)") }
        XCTAssertGreaterThan(peak, ListenStopRule.fromSettings.silencePeak, "FakeMirroring's speech was not heard")
    }

    func testListenHearsTheWordsTheAppSpeaks() {
        speak()
        let outcome = AudioListener.listen(
            bridge: bridge, seconds: 6, language: "en-US",
            capturer: ScreenCaptureKitAudio(), transcriber: OnDeviceTranscriber())
        if #available(macOS 26.0, *) {
            XCTAssertFalse(outcome.isError, outcome.text)
            let heard = outcome.text.lowercased()
            for word in expectedWords {
                XCTAssertTrue(heard.contains(word), "'\(word)' not in \(outcome.text)")
            }
        } else {
            XCTAssertTrue(outcome.isError)
            XCTAssertTrue(outcome.text.contains("macOS 26"), outcome.text)
        }
    }

    /// Most seconds to wait for speech a previous test started to finish playing.
    private let quietWaitLimit: Double = 30
    /// Length of each probe recording while waiting for quiet.
    private let quietProbeSeconds: Double = 1

    /// Wait until FakeMirroring plays nothing: a sentence another test asked for can
    /// outlast that test's own recording on a slow runner and leak into this one.
    private func waitForQuiet() throws {
        let pid = try XCTUnwrap(bridge.findProcess()?.processIdentifier, "FakeMirroring is not running")
        let rule = ListenStopRule.fromSettings
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("quiet-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: file) }
        var waited: Double = 0
        while waited < quietWaitLimit {
            let reply = ScreenCaptureKitAudio().captureAudio(
                pid: pid, seconds: quietProbeSeconds, stopRule: rule, to: file)
            guard case .recorded(let peak, _, _) = reply else { return XCTFail("expected a recording, got \(reply)") }
            if peak < rule.silencePeak { return }
            waited += quietProbeSeconds
        }
        XCTFail("FakeMirroring still played sound after \(quietWaitLimit) s")
    }

    func testSilenceIsReportedAsSilence() throws {
        try waitForQuiet()
        let outcome = AudioListener.listen(
            bridge: bridge, seconds: 2, language: "en-US",
            capturer: ScreenCaptureKitAudio(), transcriber: OnDeviceTranscriber())
        XCTAssertFalse(outcome.isError, outcome.text)
        XCTAssertTrue(outcome.text.hasPrefix("Nothing played during the 2 s"), outcome.text)
    }
}
