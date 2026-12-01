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
// ABOUTME: H.264 bitstream conversions for the viewer: AVCC length-prefixed NAL units to Annex-B start codes, SPS/PPS first.
// ABOUTME: Also splits Annex-B into NAL units and names the WebCodecs codec string (avc1.PPCCLL) a stream's SPS declares.

import CoreMedia
import Foundation

/// Pure conversions between the H.264 framings VideoToolbox produces (AVCC:
/// each NAL unit prefixed by its big-endian length) and the one Open H.264
/// and WebCodecs consume without a decoder description (Annex-B: each NAL
/// unit preceded by a start code).
enum H264AnnexB {

    /// The four-byte start code put before every NAL unit.
    static let startCode: [UInt8] = [0, 0, 0, 1]

    /// NAL unit types (ITU-T H.264 table 7-1) the viewer looks at.
    enum NALType {
        static let nonIDRSlice: UInt8 = 1
        static let idrSlice: UInt8 = 5
        static let sps: UInt8 = 7
        static let pps: UInt8 = 8
    }

    /// The low five bits of a NAL unit's first byte.
    static let nalTypeMask: UInt8 = 0x1F

    /// Annex-B for an AVCC sample whose NAL units carry `lengthSize`-byte
    /// (1, 2 or 4) big-endian lengths, with `parameterSets` (raw SPS and PPS
    /// NAL units) put first when given.
    static func annexB(fromAVCC avcc: [UInt8], lengthSize: Int, parameterSets: [[UInt8]] = []) throws -> [UInt8] {
        guard [1, 2, 4].contains(lengthSize) else {
            throw VideoEncodingError.malformedOutput("NAL length size \(lengthSize)")
        }
        var out: [UInt8] = []
        out.reserveCapacity(avcc.count + parameterSets.reduce(0) { $0 + $1.count + startCode.count })
        for set in parameterSets {
            out.append(contentsOf: startCode)
            out.append(contentsOf: set)
        }
        var offset = 0
        while offset < avcc.count {
            guard offset + lengthSize <= avcc.count else {
                throw VideoEncodingError.malformedOutput("truncated NAL length at byte \(offset)")
            }
            var length = 0
            for index in 0..<lengthSize { length = length << 8 | Int(avcc[offset + index]) }
            offset += lengthSize
            guard length > 0, offset + length <= avcc.count else {
                throw VideoEncodingError.malformedOutput("NAL of \(length) bytes at byte \(offset) overruns the sample")
            }
            out.append(contentsOf: startCode)
            out.append(contentsOf: avcc[offset..<(offset + length)])
            offset += length
        }
        return out
    }

    /// The SPS and PPS NAL units of an H.264 format description, in order,
    /// and the NAL length size its samples use.
    static func parameterSets(of description: CMFormatDescription) throws -> (sets: [[UInt8]], lengthSize: Int) {
        var count = 0
        var lengthSize: Int32 = 0
        var status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            description, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: &lengthSize)
        guard status == noErr else { throw VideoEncodingError.malformedOutput("no parameter sets (\(status))") }
        var sets: [[UInt8]] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                description, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            guard status == noErr, let pointer else {
                throw VideoEncodingError.malformedOutput("parameter set \(index) unreadable (\(status))")
            }
            sets.append(Array(UnsafeBufferPointer(start: pointer, count: size)))
        }
        return (sets, Int(lengthSize))
    }

    /// The NAL units of an Annex-B stream, start codes (three or four bytes) removed.
    static func nalUnits(in annexB: [UInt8]) -> [[UInt8]] {
        var starts: [(codeStart: Int, payload: Int)] = []
        var index = 0
        while index + 2 < annexB.count {
            if annexB[index] == 0, annexB[index + 1] == 0, annexB[index + 2] == 1 {
                let codeStart = index > 0 && annexB[index - 1] == 0 ? index - 1 : index
                starts.append((codeStart, index + 3))
                index += 3
            } else {
                index += 1
            }
        }
        return starts.enumerated().map { position, start in
            let end = position + 1 < starts.count ? starts[position + 1].codeStart : annexB.count
            return Array(annexB[start.payload..<max(start.payload, end)])
        }
    }

    /// The NAL unit types of an Annex-B stream, in order.
    static func nalUnitTypes(in annexB: [UInt8]) -> [UInt8] {
        nalUnits(in: annexB).compactMap { $0.first.map { $0 & nalTypeMask } }
    }

    /// The WebCodecs codec string ("avc1.PPCCLL": profile_idc, constraint
    /// flags, level_idc in hex) an SPS NAL unit declares; nil for a NAL unit
    /// that is not an SPS or too short.
    static func codecString(sps: [UInt8]) -> String? {
        guard sps.count >= 4, sps[0] & nalTypeMask == NALType.sps else { return nil }
        return String(format: "avc1.%02X%02X%02X", sps[1], sps[2], sps[3])
    }
}
