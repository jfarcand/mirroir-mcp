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
// ABOUTME: Tests the gate that bounds an in-process Vision read: it finishes, times out, refuses a second, reopens.
// ABOUTME: A read that never answers is a closure parked on a semaphore, the way Vision parks on its compiler (GitHub #103).

import Foundation
import XCTest
@testable import mirroir_mcp

final class VisionReadGateTests: XCTestCase {

    private struct Failed: Error, Equatable {}

    private static let line = RecognizedTextLine(text: "Search", boundingBox: CGRect(x: 0.4, y: 0.1, width: 0.2, height: 0.03),
                                          confidence: 1)

    func testAReadWithinTheBoundIsReturned() {
        let gate = VisionReadGate()
        guard case .finished(.success(let lines)) = gate.run(waitingAtMost: 5, { [Self.line] }) else {
            return XCTFail("a quick read finishes")
        }
        XCTAssertEqual(lines, [Self.line])
    }

    func testAFailedReadIsReturnedAsItsError() {
        let gate = VisionReadGate()
        guard case .finished(.failure(let error)) = gate.run(waitingAtMost: 5, { throw Failed() }) else {
            return XCTFail("a failed read finishes with its error")
        }
        XCTAssertEqual(error as? Failed, Failed())
    }

    /// The caller stops waiting at the bound; the read goes on, and until it
    /// ends every other read is refused at once rather than queued behind it.
    /// Once it ends, the gate is open again.
    func testAParkedReadTimesOutKeepsRunningAndHoldsTheGate() {
        let gate = VisionReadGate()
        let release = DispatchSemaphore(value: 0)
        let ended = expectation(description: "the parked read ends once released")

        let started = Date()
        guard case .timedOut(let seconds) = gate.run(waitingAtMost: 0.2, {
            release.wait()
            ended.fulfill()
            return []
        }) else { return XCTFail("a parked read times out") }
        XCTAssertEqual(seconds, 0.2)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "the caller waited past the bound")

        guard case .busy = gate.run(waitingAtMost: 5, { [] }) else {
            return XCTFail("a read behind a running one is refused")
        }

        release.signal()
        wait(for: [ended], timeout: 5)
        let reopened = expectation(description: "the gate reopens")
        DispatchQueue.global().async {
            for _ in 0..<50 {
                if case .finished = gate.run(waitingAtMost: 1, { [Self.line] }) {
                    reopened.fulfill()
                    return
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        wait(for: [reopened], timeout: 5)
    }

    /// A process about to exit waits for the read it stopped waiting for: the
    /// compile that read runs is saved only if it finishes.
    func testWaitingUntilIdleFollowsTheParkedRead() {
        let gate = VisionReadGate()
        XCTAssertTrue(gate.waitUntilIdle(atMost: 0), "an idle gate is idle at once")
        let release = DispatchSemaphore(value: 0)
        guard case .timedOut = gate.run(waitingAtMost: 0.1, { release.wait(); return 0 }) else {
            return XCTFail("a parked read times out")
        }
        XCTAssertTrue(gate.isBusy)
        XCTAssertFalse(gate.waitUntilIdle(atMost: 0.2), "still parked")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { release.signal() }
        XCTAssertTrue(gate.waitUntilIdle(atMost: 5))
        XCTAssertFalse(gate.isBusy)
    }

    func testAPreflightWaitsForTheCompileItsWarmUpStarted() {
        let gate = VisionReadGate()
        let release = DispatchSemaphore(value: 0)
        _ = gate.run(waitingAtMost: 0.1) { release.wait(); return 0 }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { release.signal() }
        var reports: [String] = []
        TestRunner.waitForModelCompile(gate: gate) { reports.append($0) }
        XCTAssertFalse(gate.isBusy, "the run went on before the compile ended")
        XCTAssertEqual(reports.count, 1)
        XCTAssertTrue(reports.first?.hasPrefix("Vision's text model compiled in") == true, "\(reports)")
    }

    func testAPreflightWithNothingCompilingDoesNotWait() {
        var reports: [String] = []
        TestRunner.waitForModelCompile(gate: VisionReadGate()) { reports.append($0) }
        XCTAssertEqual(reports, [])
    }

    /// A failure that lists the screen's text says when that text came from
    /// the fast fallback, so a garbled list is not taken for the screen.
    func testAFallbackReadIsNamedInAFailureAndUnfitForASafetyCheck() {
        var result = ScreenDescriber.DescribeResult(elements: [], screenshotBase64: "")
        XCTAssertEqual(result.fallbackNote, "")
        XCTAssertNil(result.unfitForSafetyCheck)
        result.textReading = VisionReadReport.Reading(
            number: 1, level: .fast, fallback: "the accurate read took longer than 15 s")
        XCTAssertTrue(result.fallbackNote.contains("read at the fast level (the accurate read took longer than 15 s)"))
        XCTAssertEqual(result.unfitForSafetyCheck,
                       "it was read only at the fast level: the accurate read took longer than 15 s")
    }

    func testStatusSaysReadsFallBackWhileARequestRuns() {
        let gate = VisionReadGate()
        let report = VisionReadReport()
        XCTAssertNil(MirroringHealth.fallbackStatusLine(gate: gate, report: report))
        let release = DispatchSemaphore(value: 0)
        _ = gate.run(waitingAtMost: 0.05) { release.wait(); return 0 }
        report.record(level: .fast, fallback: "the accurate read took longer than 15 s")
        XCTAssertTrue(MirroringHealth.fallbackStatusLine(gate: gate, report: report)?
            .contains("screen reads use the fast level") == true)
        release.signal()
        XCTAssertTrue(gate.waitUntilIdle(atMost: 5))
        XCTAssertNil(MirroringHealth.fallbackStatusLine(gate: gate, report: report), "the run ended")
    }

    func testTheReportKnowsWhichReadIsNew() {
        let report = VisionReadReport()
        XCTAssertNil(report.latest)
        let before = report.latest
        report.record(level: .fast, fallback: "the accurate read took longer than 15 s")
        let reading = report.reading(after: before)
        XCTAssertEqual(reading?.level, .fast)
        XCTAssertEqual(reading?.fallback, "the accurate read took longer than 15 s")
        XCTAssertNil(report.reading(after: reading), "no read since")
    }
}
