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
// ABOUTME: Smoke tests for the VideoToolbox H.264 encoder on synthetic BGRA frames: IDR first with SPS/PPS, then P frames.
// ABOUTME: Pins keyframe requests, a size change starting a new context (odd sizes too), and the Open H.264 rect it packs.

import CoreVideo
import Foundation
import XCTest
@testable import mirroir_mcp

final class H264FrameEncoderTests: XCTestCase {

    /// How long one encode may take to come back, generous for a software encoder on a CI VM.
    private static let outputTimeout: TimeInterval = 10

    private final class Outputs: @unchecked Sendable {
        let lock = NSLock()
        var frames: [EncodedVideoFrame] = []
        var errors: [VideoEncodingError] = []
        func count() -> Int { lock.withLock { frames.count + errors.count } }
    }

    private func waitFor(_ outputs: Outputs, count: Int) {
        let deadline = Date().addingTimeInterval(Self.outputTimeout)
        while outputs.count() < count, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
    }

    private func encodeFrames(_ sizes: [(Int, Int)], keyframeAt: Int? = nil) throws -> [EncodedVideoFrame] {
        let outputs = Outputs()
        let encoder = H264FrameEncoder(bitrate: 1_000_000, maxFps: 30, keyframeIntervalSeconds: 60) { result in
            outputs.lock.withLock {
                switch result {
                case .success(let frame): outputs.frames.append(frame)
                case .failure(let error): outputs.errors.append(error)
                }
            }
        }
        defer { encoder.invalidate() }
        for (index, size) in sizes.enumerated() {
            if index == keyframeAt { encoder.requestKeyframe() }
            encoder.encode(try WindowFrameFixtures.frame(width: size.0, height: size.1,
                                                         sequence: UInt64(index + 1), shade: UInt8(index * 20)))
            waitFor(outputs, count: index + 1)
        }
        return try outputs.lock.withLock {
            XCTAssertEqual(outputs.errors, [])
            guard outputs.frames.count == sizes.count else {
                throw EncoderTestError.missingOutput(outputs.frames.count)
            }
            return outputs.frames
        }
    }

    private enum EncoderTestError: Error { case missingOutput(Int) }

    func testFirstFrameIsIDRWithParameterSetsThenPFrames() throws {
        let frames = try encodeFrames(Array(repeating: (64, 48), count: 4))
        XCTAssertEqual(frames.map(\.sequence), [1, 2, 3, 4])
        let first = frames[0]
        XCTAssertTrue(first.isKeyframe)
        XCTAssertTrue(first.startsNewContext)
        XCTAssertEqual(Array(H264AnnexB.nalUnitTypes(in: first.annexB).prefix(2)), [7, 8])
        XCTAssertTrue(H264AnnexB.nalUnitTypes(in: first.annexB).contains(5))
        let sps = try XCTUnwrap(H264AnnexB.nalUnits(in: first.annexB).first)
        XCTAssertEqual(H264FrameOrder.inDisplayOrder(sps), sps, "a decoder must hold no frame back")
        // Baseline family: profile_idc 66. The hardware encoder also sets
        // constraint_set1 (Constrained Baseline); the software one may not.
        XCTAssertEqual(sps[1], 0x42)
        XCTAssertEqual(H264AnnexB.codecString(sps: sps)?.hasPrefix("avc1.42"), true)
        for later in frames.dropFirst() {
            XCTAssertFalse(later.isKeyframe)
            XCTAssertFalse(later.startsNewContext)
            XCTAssertFalse(H264AnnexB.nalUnitTypes(in: later.annexB).contains(7))
            XCTAssertTrue(H264AnnexB.nalUnitTypes(in: later.annexB).contains(1))
        }
    }

    func testRequestedKeyframeIsIDRWithoutNewContext() throws {
        let frames = try encodeFrames(Array(repeating: (64, 48), count: 3), keyframeAt: 2)
        XCTAssertTrue(frames[2].isKeyframe)
        XCTAssertFalse(frames[2].startsNewContext)
        XCTAssertEqual(Array(H264AnnexB.nalUnitTypes(in: frames[2].annexB).prefix(2)), [7, 8])
    }

    func testSizeChangeStartsANewContextAtOddSizes() throws {
        let frames = try encodeFrames([(64, 48), (65, 47), (65, 47)])
        XCTAssertTrue(frames[1].isKeyframe)
        XCTAssertTrue(frames[1].startsNewContext)
        XCTAssertEqual(frames[1].pixelWidth, 65)
        XCTAssertEqual(frames[1].pixelHeight, 47)
        XCTAssertFalse(frames[2].startsNewContext)
    }

    func testOpenH264RectCoversTheFrameWithResetOnNewContext() throws {
        let frame = EncodedVideoFrame(sequence: 1, windowID: 7, annexB: [0, 0, 0, 1, 0x65], isKeyframe: true,
                                      startsNewContext: true, pixelWidth: 10, pixelHeight: 20, encodeSeconds: 0)
        let rect = frame.openH264Rect()
        XCTAssertEqual(rect.rect, RFBRect(x: 0, y: 0, width: 10, height: 20))
        XCTAssertEqual(rect.encoding, RFBEncoding.openH264)
        XCTAssertEqual(Array(rect.payload.prefix(8)), [0, 0, 0, 5, 0, 0, 0, 1])
        XCTAssertEqual(Array(frame.openH264Rect(resetContext: false).payload.prefix(8)), [0, 0, 0, 5, 0, 0, 0, 0])
    }
}
