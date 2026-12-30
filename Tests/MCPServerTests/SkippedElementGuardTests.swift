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
// ABOUTME: Tests that a live tap on text the owner's skipElements names is refused, by point and by label.
// ABOUTME: The same screens are read at two window sizes, because the mirrored window is resized freely.

import CoreGraphics
import XCTest
import HelperLib
@testable import mirroir_mcp

final class SkippedElementGuardTests: XCTestCase {

    private static let sizes = [CGSize(width: 212, height: 471), CGSize(width: 410, height: 890)]

    /// A text at shares of the window, 20% of it wide.
    private func el(_ text: String, _ x: Double, _ y: Double, in size: CGSize) -> TapPoint {
        TapPoint(text: text, tapX: x * size.width, tapY: y * size.height, confidence: 0.9, width: 0.2 * size.width)
    }

    /// Two list rows, two buttons side by side, and a toolbar icon over its caption.
    private func screen(_ size: CGSize) -> [TapPoint] {
        [el("Rename", 0.2, 0.30, in: size), el("Delete Account", 0.2, 0.36, in: size),
         el("Cancel", 0.25, 0.60, in: size), el("Delete", 0.75, 0.60, in: size),
         TapPoint(text: CoreMLElementDetector.iconLabel, tapX: 0.5 * size.width, tapY: 0.90 * size.height, confidence: 1),
         el("Delete", 0.5, 0.94, in: size), el("Share", 0.2, 0.94, in: size)]
    }

    private func policy(_ patterns: [String]) -> PermissionPolicy {
        PermissionPolicy(skipPermissions: true, config: PermissionConfig(skipElements: patterns))
    }

    private func refusal(_ target: BlockedAppTapGuard.Target, _ size: CGSize,
                         _ policy: PermissionPolicy) -> String? {
        let bridge = StubBridge()
        bridge.windowInfo = WindowInfo(windowID: 1, position: .zero, size: size, pid: 1)
        let describer = StubDescriber()
        describer.describeResult = ScreenDescriber.DescribeResult(elements: screen(size), screenshotBase64: "img")
        return BlockedAppTapGuard.refusal(target: target, bridge: bridge, describer: describer, policy: policy)
    }

    private func at(_ x: Double, _ y: Double, _ size: CGSize) -> BlockedAppTapGuard.Target {
        .point(CGPoint(x: x * size.width, y: y * size.height))
    }

    func testAListedElementIsRefusedWhereverItIsPressed() {
        for size in Self.sizes {
            for (x, y) in [(0.2, 0.36), (0.9, 0.36), (0.75, 0.61), (0.5, 0.90)] {
                let refusal = refusal(at(x, y, size), size, policy(["delete"]))
                XCTAssertTrue(refusal?.contains("skipElements") == true, "\(x), \(y) at \(size)")
            }
        }
    }

    func testItsNeighboursAreAllowed() {
        for size in Self.sizes {
            for (x, y) in [(0.2, 0.30), (0.9, 0.30), (0.25, 0.60), (0.2, 0.90), (0.5, 0.75)] {
                XCTAssertNil(refusal(at(x, y, size), size, policy(["delete"])), "\(x), \(y) at \(size)")
            }
        }
    }

    /// A step may name part of the text: what counts is the element it presses.
    func testALabelIsCheckedAsTheElementItFinds() {
        let size = Self.sizes[0]
        XCTAssertNotNil(refusal(.label("Account"), size, policy(["Delete Account"])))
        XCTAssertNotNil(refusal(.label(TapStepPoint.format(x: 0.2 * size.width, y: 0.36 * size.height)),
                                size, policy(["/^delete acc/"])))
        XCTAssertNil(refusal(.label("Rename"), size, policy(["Delete Account"])))
    }

    /// The owner needs the entry to correct the list: a short one also matches inside other words.
    func testTheRefusalNamesTheEntryThatMatched() {
        let refusal = refusal(.label("Rename"), Self.sizes[0], policy(["Delete", "name"]))
        XCTAssertTrue(refusal?.contains("the entry 'name' of skipElements") == true, refusal ?? "nil")
    }

    func testDoctorSaysWhatTheListStopsAndNamesAnUnreadableFile() {
        let reads = PermissionFileCheck.run(PermissionReading(config: PermissionConfig(skipElements: ["Delete"])))
        XCTAssertEqual(reads.status, .passed)
        XCTAssertTrue(reads.detail.contains("skipElements (1) stops exploration and live taps"))
        let broken = PermissionFileCheck.run(PermissionReading(config: nil, problem: "p.json cannot be read: x"))
        XCTAssertEqual(broken.status, .failed)
        XCTAssertEqual(broken.detail, "p.json cannot be read: x")
    }

    /// The explorer's own patterns ("delete", "purchase"...) stop no live tap unless the owner lists them.
    func testNothingIsRefusedWithoutAList() {
        XCTAssertNil(refusal(.label("Delete Account"), Self.sizes[0], policy([])))
    }

    func testAPersonTappingInTheViewerIsNotChecked() {
        ToolCaller.$current.withValue(.viewer) {
            XCTAssertNil(refusal(.label("Delete Account"), Self.sizes[0], policy(["delete"])))
        }
    }

    func testAScreenThatCannotBeReadIsRefused() {
        let bridge = StubBridge()
        bridge.windowInfo = WindowInfo(windowID: 1, position: .zero, size: Self.sizes[0], pid: 1)
        let describer = StubDescriber()
        describer.describeResult = nil
        XCTAssertTrue(BlockedAppTapGuard.refusal(
            target: .label("Rename"), bridge: bridge, describer: describer, policy: policy(["delete"]))?
            .contains("could not be read") == true)
    }

    /// `run_steps` refuses the step and sends nothing.
    func testRunStepsStopsBeforeTheTap() throws {
        let size = Self.sizes[1]
        let bridge = StubBridge()
        bridge.windowInfo = WindowInfo(windowID: 1, position: .zero, size: size, pid: 1)
        let describer = StubDescriber()
        describer.describeResult = ScreenDescriber.DescribeResult(elements: screen(size), screenshotBase64: "img")
        let input = StubInput()
        let executor = StepExecutor(bridge: bridge, input: input, describer: describer, capture: StubCapture(),
                                    config: .default)
        let report = InlineStepRunner.run([.tap(label: "Delete Account")], executor: executor, policy: policy(["delete"]))
        XCTAssertTrue(report.failed)
        XCTAssertTrue(input.tapCalls.isEmpty)
    }
}
