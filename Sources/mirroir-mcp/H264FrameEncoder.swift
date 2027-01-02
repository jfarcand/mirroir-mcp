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
// ABOUTME: Real-time H.264 encoding of window frames with VideoToolbox: Constrained Baseline, no reordering, Annex-B out.
// ABOUTME: Keyframes on request, on a size change and every few seconds; packs each frame into an Open H.264 RFB rectangle.

import CoreMedia
import CoreVideo
import Foundation
import HelperLib
import VideoToolbox

/// Production `VideoFrameEncoding`: one `VTCompressionSession`, recreated
/// whenever the frame size changes.
///
/// Profile: Constrained Baseline (`avc1.42C0xx` from the hardware encoder),
/// the profile every H.264 decoder implements, so any browser's WebCodecs and
/// any VNC client with an H.264 decoder can play it. WebCodecs reads an
/// Annex-B stream when it is given no decoder description (W3C AVC WebCodecs
/// registration), which is what Open H.264 carries. The stream needs no
/// B-frames (no reordering in real time), and CABAC, the one Main-profile tool
/// it gives up, saves a modest share of bitrate. The software encoder (a Mac
/// without a hardware H.264 encoder, a CI VM) refuses the Constrained Baseline
/// level constant and takes plain Baseline, whose stream VideoToolbox writes
/// with no Baseline-only tools, so the same decoders play it.
///
/// Call `encode` from one serial queue. Output reaches `output` in frame order
/// on `outputQueue`, never on the caller's thread.
final class H264FrameEncoder: VideoFrameEncoding, @unchecked Sendable {
    // @unchecked Sendable: the session and its flags are only touched under
    // `lock`; VideoToolbox's output handler reads none of them.

    /// The serial queue output is delivered on.
    let outputQueue = DispatchQueue(label: "mirroir.viewer.h264", qos: .userInteractive)

    private let bitrate: Int
    private let maxFps: Int
    private let keyframeIntervalSeconds: Double
    private let output: @Sendable (Result<EncodedVideoFrame, VideoEncodingError>) -> Void

    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var sessionWidth = 0
    private var sessionHeight = 0
    private var keyframeRequested = false
    private var invalidated = false

    init(bitrate: Int = EnvConfig.viewerVideoBitrate,
         maxFps: Int = EnvConfig.viewerMaxFps,
         keyframeIntervalSeconds: Double = TimingConstants.viewerKeyframeIntervalSeconds,
         output: @escaping @Sendable (Result<EncodedVideoFrame, VideoEncodingError>) -> Void) {
        self.bitrate = bitrate
        self.maxFps = maxFps
        self.keyframeIntervalSeconds = keyframeIntervalSeconds
        self.output = output
    }

    deinit {
        if let session { VTCompressionSessionInvalidate(session) }
    }

    func requestKeyframe() {
        lock.withLock { keyframeRequested = true }
    }

    func invalidate() {
        lock.withLock {
            invalidated = true
            tearDownSession()
        }
    }

    func encode(_ frame: WindowFrame) {
        let started = DispatchTime.now().uptimeNanoseconds
        lock.withLock {
            guard !invalidated else { return }
            var startsNewContext = false
            if session == nil || sessionWidth != frame.pixelWidth || sessionHeight != frame.pixelHeight {
                tearDownSession()
                switch makeSession(width: frame.pixelWidth, height: frame.pixelHeight) {
                case .success(let made):
                    session = made
                    sessionWidth = frame.pixelWidth
                    sessionHeight = frame.pixelHeight
                    startsNewContext = true
                case .failure(let error):
                    outputQueue.async { [output] in output(.failure(error)) }
                    return
                }
            }
            guard let session else { return }
            let forceKeyframe = startsNewContext || keyframeRequested
            keyframeRequested = false
            let properties: CFDictionary? = forceKeyframe
                ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
            let width = frame.pixelWidth
            let height = frame.pixelHeight
            let (sequence, windowID) = (frame.sequence, frame.windowID)
            let newContext = startsNewContext
            let deliver = output
            let queue = outputQueue
            let status = VTCompressionSessionEncodeFrame(
                session, imageBuffer: frame.pixelBuffer,
                presentationTimeStamp: CMTime(value: CMTimeValue(frame.deliveredAt), timescale: 1_000_000_000),
                duration: .invalid, frameProperties: properties, infoFlagsOut: nil
            ) { status, flags, sampleBuffer in
                let result = Self.encoded(status: status, flags: flags, sampleBuffer: sampleBuffer,
                                          sequence: sequence, windowID: windowID, width: width, height: height,
                                          startsNewContext: newContext, started: started)
                guard let result else { return }
                queue.async { deliver(result) }
            }
            if status != noErr {
                // A refused frame leaves no keyframe behind: ask for one next time.
                keyframeRequested = keyframeRequested || forceKeyframe
                if startsNewContext { tearDownSession() }
                outputQueue.async { [output] in output(.failure(.encodeFailed(status: status))) }
            }
        }
    }

    // MARK: - Session (under lock)

    /// The profiles asked for, in order; the first the encoder takes is used.
    static var profilePreference: [CFString] {
        [kVTProfileLevel_H264_ConstrainedBaseline_AutoLevel, kVTProfileLevel_H264_Baseline_AutoLevel]
    }

    private func makeSession(width: Int, height: Int) -> Result<VTCompressionSession, VideoEncodingError> {
        var made: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        guard status == noErr, let made else {
            return .failure(.sessionCreationFailed(status: status, width: width, height: height))
        }
        let profileSet = Self.profilePreference.contains {
            VTSessionSetProperty(made, key: kVTCompressionPropertyKey_ProfileLevel, value: $0) == noErr
        }
        guard profileSet else {
            VTCompressionSessionInvalidate(made)
            return .failure(.sessionCreationFailed(status: kVTPropertyNotSupportedErr, width: width, height: height))
        }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: kCFBooleanTrue as Any,
            kVTCompressionPropertyKey_AllowFrameReordering: kCFBooleanFalse as Any,
            kVTCompressionPropertyKey_AverageBitRate: bitrate,
            kVTCompressionPropertyKey_ExpectedFrameRate: maxFps,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: keyframeIntervalSeconds,
        ]
        for (key, value) in properties {
            let set = VTSessionSetProperty(made, key: key, value: value as CFTypeRef)
            guard set == noErr else {
                VTCompressionSessionInvalidate(made)
                return .failure(.sessionCreationFailed(status: set, width: width, height: height))
            }
        }
        VTCompressionSessionPrepareToEncodeFrames(made)
        return .success(made)
    }

    private func tearDownSession() {
        guard let session else { return }
        // Flush, so the old session's last frames reach the output before the
        // new session's first.
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)
        self.session = nil
    }

    // MARK: - Output (VideoToolbox's thread)

    /// The encoded frame, an error, or nil for a frame the encoder dropped.
    private static func encoded(status: OSStatus, flags: VTEncodeInfoFlags, sampleBuffer: CMSampleBuffer?,
                                sequence: UInt64, windowID: CGWindowID, width: Int, height: Int,
                                startsNewContext: Bool, started: UInt64) -> Result<EncodedVideoFrame, VideoEncodingError>? {
        guard status == noErr else { return .failure(.encodeFailed(status: status)) }
        guard !flags.contains(.frameDropped), let sampleBuffer,
              let data = sampleBuffer.dataBuffer, let description = sampleBuffer.formatDescription else { return nil }
        let length = CMBlockBufferGetDataLength(data)
        var avcc = [UInt8](repeating: 0, count: length)
        let copied = avcc.withUnsafeMutableBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: length, destination: base)
        }
        guard copied == noErr else { return .failure(.malformedOutput("block buffer copy failed (\(copied))")) }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[CFString: Any]]
        let isKeyframe = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) != true
        do {
            let parameters = try H264AnnexB.parameterSets(of: description)
            let annexB = try H264AnnexB.annexB(fromAVCC: avcc, lengthSize: parameters.lengthSize,
                                               parameterSets: isKeyframe ? parameters.sets.map { H264FrameOrder.inDisplayOrder($0) ?? $0 } : [])
            let seconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000
            return .success(EncodedVideoFrame(
                sequence: sequence, windowID: windowID, annexB: annexB, isKeyframe: isKeyframe,
                startsNewContext: startsNewContext, pixelWidth: width, pixelHeight: height, encodeSeconds: seconds))
        } catch let error as VideoEncodingError {
            return .failure(error)
        } catch {
            return .failure(.malformedOutput("\(error)"))
        }
    }
}

extension EncodedVideoFrame {
    /// This frame as one Open H.264 rectangle covering the whole framebuffer.
    /// The first frame of a new encoder session carries ResetContext, so a
    /// client drops the old size's decoder; `resetContext` overrides that for
    /// a client that needs a reset of its own (one that just joined).
    func openH264Rect(resetContext: Bool? = nil) -> RFBEncodedRect {
        RFBPseudoRect.openH264(
            rect: RFBRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight),
            flags: (resetContext ?? startsNewContext) ? .resetContext : [], annexB: annexB)
    }
}
