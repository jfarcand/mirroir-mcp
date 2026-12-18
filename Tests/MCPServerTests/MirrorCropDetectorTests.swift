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
// ABOUTME: Tests the cropped-mirror detector on drawn frames: a centred cutout, one moved by a crop,
// ABOUTME: dark and sideways frames it must not judge, and the doctor line each verdict gives.

import CoreGraphics
import Foundation
import XCTest

@testable import mirroir_mcp

final class MirrorCropDetectorTests: XCTestCase {

    /// A portrait frame like the mirror's: black margins, a lit screen, and a
    /// black cutout at the top, centred unless `cutoutShift` moves it (a share
    /// of the screen's width, positive to the right).
    private func frame(width: Int = 400, height: Int = 860, cutoutShift: Double = 0,
                       cutoutRows: Int = 40, screenLevel: UInt8 = 200) -> CGImage? {
        let margin = 16
        let screen = margin..<(width - margin)
        let cutoutWidth = Int(Double(screen.count) * 0.3)
        let cutoutCentre = Double(screen.lowerBound + screen.upperBound) / 2 + cutoutShift * Double(screen.count)
        let cutout = Int(cutoutCentre) - cutoutWidth / 2 ..< Int(cutoutCentre) + cutoutWidth / 2
        let cutoutTop = 20
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in margin..<(height - margin) {
            for x in screen {
                let inCutout = cutout.contains(x) && (cutoutTop..<cutoutTop + cutoutRows).contains(y)
                let level: UInt8 = inCutout ? 0 : screenLevel
                let base = (y * width + x) * 4
                bytes[base] = level
                bytes[base + 1] = level
                bytes[base + 2] = level
            }
        }
        for index in stride(from: 3, to: bytes.count, by: 4) { bytes[index] = 255 }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func verdict(_ image: CGImage?) throws -> MirrorCropDetector.Verdict {
        MirrorCropDetector.verdict(for: try XCTUnwrap(image))
    }

    func testCentredCutoutReadsCentred() throws {
        guard case .centred(let offset) = try verdict(frame()) else {
            return XCTFail("a centred cutout must read centred")
        }
        XCTAssertEqual(offset, 0, accuracy: 0.003)
    }

    func testCutoutMovedRightReadsOffCentreToTheRight() throws {
        guard case .offCentre(let offset) = try verdict(frame(cutoutShift: 0.025)) else {
            return XCTFail("a cutout 2.5% to the right must read off centre")
        }
        XCTAssertEqual(offset, 0.025, accuracy: 0.004)
    }

    func testCutoutMovedLeftReadsOffCentreToTheLeft() throws {
        guard case .offCentre(let offset) = try verdict(frame(cutoutShift: -0.02)) else {
            return XCTFail("a cutout 2% to the left must read off centre")
        }
        XCTAssertLessThan(offset, 0)
    }

    func testShiftBelowTheThresholdStillReadsCentred() throws {
        guard case .centred = try verdict(frame(cutoutShift: 0.004)) else {
            return XCTFail("a shift under the threshold must not warn")
        }
    }

    func testDarkScreenIsInconclusive() throws {
        XCTAssertEqual(try verdict(frame(screenLevel: 20)), .inconclusive)
    }

    func testLandscapeFrameIsInconclusive() throws {
        XCTAssertEqual(try verdict(frame(width: 860, height: 400)), .inconclusive)
    }

    func testTooFewRowsThroughTheCutoutIsInconclusive() throws {
        XCTAssertEqual(try verdict(frame(cutoutRows: MirrorCropDetector.minimumRows - 5)), .inconclusive)
    }

    func testRowWithoutACentralDarkRunGivesNoOffset() {
        let row = [false] + Array(repeating: true, count: 98) + [false]
        XCTAssertNil(MirrorCropDetector.offset(of: row, extent: 1..<99))
    }

    // MARK: - Doctor line

    func testOffCentreWarnsWithTheMissingSideAndShare() {
        let check = DoctorFramingCheck.verdict(.offCentre(offset: 0.025))
        XCTAssertEqual(check.status, .warned)
        XCTAssertEqual(check.detail, "the mirror shows the iPhone screen cropped: about 5% of its right side is missing")
        XCTAssertNotNil(check.fixHint)
    }

    func testOffCentreToTheLeftNamesTheLeftSide() {
        XCTAssertTrue(DoctorFramingCheck.verdict(.offCentre(offset: -0.01)).detail.contains("left side"))
    }

    func testCentredPasses() {
        let check = DoctorFramingCheck.verdict(.centred(offset: 0.0005))
        XCTAssertEqual(check.status, .passed)
        XCTAssertNil(check.fixHint)
    }

    func testInconclusiveSaysItWasNotMeasured() {
        let check = DoctorFramingCheck.verdict(.inconclusive)
        XCTAssertEqual(check.status, .passed)
        XCTAssertTrue(check.detail.hasPrefix("not measured"))
    }

    func testUndecodableFrameGivesNoLine() {
        XCTAssertNil(DoctorFramingCheck.run(frameBase64: "not a frame"))
    }
}
