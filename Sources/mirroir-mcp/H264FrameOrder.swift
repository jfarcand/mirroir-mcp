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
// ABOUTME: Writes in an H.264 stream's sequence header that its frames are in display order, which VideoToolbox leaves out.
// ABOUTME: Without it a browser's hardware decoder holds back the last frames, so a screen that stops moving never shows its end.

import Foundation

/// Edits of a sequence parameter set (ITU-T H.264, 7.3.2.1.1 and annex E). A
/// decoder that is not told how many frames may be reordered assumes as many
/// as its picture buffer holds, and keeps that many back.
enum H264FrameOrder {

    /// Profiles without the extra fields of the High family; the viewer's encoder writes no other.
    private static let plainProfiles: Set<UInt8> = [66, 77, 88]
    /// aspect_ratio_idc that is followed by a width and a height.
    private static let extendedAspectRatio = 255
    /// What the standard takes when `bitstream_restriction_flag` is 0.
    private static let (bytesDenominator, bitsDenominator, vectorLength) = (2, 1, 15)

    /// `sps` saying that no frame is reordered; nil when it is not a header this can read.
    ///
    /// - Parameter sps: A raw SPS NAL unit of a stream without B-frames.
    static func inDisplayOrder(_ sps: [UInt8]) -> [UInt8]? {
        guard sps.count > 4, sps[0] & H264AnnexB.nalTypeMask == H264AnnexB.NALType.sps, plainProfiles.contains(sps[1]) else {
            return nil
        }
        var bits = Reader(bytes: withoutEmulationPrevention(sps), position: 32)
        do {
            let references = try skipToUsabilityFlag(&bits)
            let start = bits.position
            let hasUsability = try bits.bit()
            if hasUsability { try skipToRestriction(&bits) }
            var out = Writer(copying: bits.bytes, count: hasUsability ? bits.position : start)
            // vui_parameters_present_flag, then every part of it absent but the last.
            if !hasUsability { out.put(1, bits: 1); out.put(0, bits: 8) }
            out.put(1, bits: 1)
            out.put(1, bits: 1)
            [bytesDenominator, bitsDenominator, vectorLength, vectorLength, 0, max(references, 1)].forEach { out.putExpGolomb($0) }
            return withEmulationPrevention(out.finished())
        } catch {
            return nil
        }
    }

    /// Read up to `vui_parameters_present_flag`. Returns max_num_ref_frames.
    private static func skipToUsabilityFlag(_ bits: inout Reader) throws -> Int {
        _ = try bits.expGolomb()
        _ = try bits.expGolomb()
        switch try bits.expGolomb() {
        case 0: _ = try bits.expGolomb()
        case 1:
            _ = try bits.bit()
            _ = try bits.expGolomb()
            _ = try bits.expGolomb()
            for _ in 0..<(try bits.expGolomb()) { _ = try bits.expGolomb() }
        default: break
        }
        let references = try bits.expGolomb()
        _ = try bits.bit()
        _ = try bits.expGolomb()
        _ = try bits.expGolomb()
        if try !bits.bit() { _ = try bits.bit() }
        _ = try bits.bit()
        if try bits.bit() { for _ in 0..<4 { _ = try bits.expGolomb() } }
        return references
    }

    /// Read the usability information up to `bitstream_restriction_flag`.
    private static func skipToRestriction(_ bits: inout Reader) throws {
        if try bits.bit(), try bits.number(8) == extendedAspectRatio { _ = try bits.number(32) }
        if try bits.bit() { _ = try bits.bit() }
        if try bits.bit() {
            _ = try bits.number(4)
            if try bits.bit() { _ = try bits.number(24) }
        }
        if try bits.bit() {
            _ = try bits.expGolomb()
            _ = try bits.expGolomb()
        }
        if try bits.bit() { _ = try bits.number(65) }
        let hasNAL = try bits.bit()
        if hasNAL { try skipBufferModel(&bits) }
        let hasVCL = try bits.bit()
        if hasVCL { try skipBufferModel(&bits) }
        if hasNAL || hasVCL { _ = try bits.bit() }
        _ = try bits.bit()
    }

    private static func skipBufferModel(_ bits: inout Reader) throws {
        let count = try bits.expGolomb() + 1
        _ = try bits.number(8)
        for _ in 0..<count {
            _ = try bits.expGolomb()
            _ = try bits.expGolomb()
            _ = try bits.bit()
        }
        _ = try bits.number(20)
    }

    // MARK: - Emulation prevention

    /// The payload without the 3 put after two zero bytes, so that no start code shows inside.
    private static func withoutEmulationPrevention(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var zeros = 0
        for byte in bytes {
            if zeros >= 2, byte == 3 {
                zeros = 0
                continue
            }
            zeros = byte == 0 ? zeros + 1 : 0
            out.append(byte)
        }
        return out
    }

    private static func withEmulationPrevention(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var zeros = 0
        for byte in bytes {
            if zeros >= 2, byte <= 3 {
                out.append(3)
                zeros = 0
            }
            zeros = byte == 0 ? zeros + 1 : 0
            out.append(byte)
        }
        return out
    }

    // MARK: - Bits

    private struct Truncated: Error {}

    private struct Reader {
        let bytes: [UInt8]
        var position: Int

        mutating func bit() throws -> Bool {
            guard position < bytes.count * 8 else { throw Truncated() }
            defer { position += 1 }
            return bytes[position / 8] >> (7 - position % 8) & 1 == 1
        }

        /// The next `count` bits; those past the size of an Int are read and dropped.
        mutating func number(_ count: Int) throws -> Int {
            var value = 0
            for _ in 0..<count { value = value << 1 | (try bit() ? 1 : 0) }
            return value
        }

        /// An unsigned or signed Exp-Golomb number, as its code number.
        mutating func expGolomb() throws -> Int {
            var zeros = 0
            while try !bit() {
                zeros += 1
                guard zeros < 32 else { throw Truncated() }
            }
            return (1 << zeros | (try number(zeros))) - 1
        }
    }

    private struct Writer {
        private var bits: [UInt8]

        init(copying bytes: [UInt8], count: Int) {
            bits = (0..<count).map { bytes[$0 / 8] >> (7 - $0 % 8) & 1 }
        }

        mutating func put(_ value: Int, bits count: Int) {
            for shift in stride(from: count - 1, through: 0, by: -1) { bits.append(UInt8(value >> shift & 1)) }
        }

        mutating func putExpGolomb(_ value: Int) {
            let code = value + 1
            let length = Int.bitWidth - code.leadingZeroBitCount
            put(0, bits: length - 1)
            put(code, bits: length)
        }

        /// The bytes, with the stop bit and the zeros that fill the last one.
        func finished() -> [UInt8] {
            let all: [UInt8] = bits + [1]
            var bytes = [UInt8](repeating: 0, count: (all.count + 7) / 8)
            for (index, bit) in all.enumerated() where bit != 0 {
                bytes[index / 8] |= UInt8(0x80) >> UInt8(index % 8)
            }
            return bytes
        }
    }
}
