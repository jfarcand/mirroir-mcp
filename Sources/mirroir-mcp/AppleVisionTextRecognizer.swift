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
// ABOUTME: Apple Vision framework backend for text recognition.
// ABOUTME: Converts VNRecognizeTextRequest observations into RawTextElements; a failed, slow or busy read goes to a fresh process.

import CoreGraphics
import Foundation
import HelperLib
import Vision

/// Recognizes text in screenshots using Apple's Vision framework (`VNRecognizeTextRequest`).
/// Coordinates are transformed from Vision's normalized bottom-left origin to
/// window-point top-left origin, with content-bounds scaling applied.
struct AppleVisionTextRecognizer: Sendable {

    /// Reads `image` in a separate process, at the given level, when the read
    /// in this process failed, took too long or could not start. See `perform(on:)`.
    var freshProcessReader: @Sendable (CGImage, OCRLevel) throws -> [RecognizedTextLine] = FreshProcessTextReader.read

    func recognizeText(
        in image: CGImage,
        windowSize: CGSize,
        contentBounds: CGRect
    ) throws -> [RawTextElement] {
        let lines = try perform(on: image)

        let mapping = WindowPointMapping(
            imageWidth: image.width, imageHeight: image.height,
            windowSize: windowSize, contentBounds: contentBounds)
        if mapping.bordersDetected {
            DebugLog.log("OCR", "Larger-mode scaling: contentBounds=\(Int(contentBounds.width))x\(Int(contentBounds.height)) yScale=\(String(format: "%.3f", mapping.yScale))")
        }

        // Convert Vision normalized coordinates (origin: bottom-left) to
        // tap-point coordinates (origin: top-left of mirroring window).
        return lines.map { line in
            mapping.element(text: line.text, bbox: line.boundingBox, confidence: line.confidence)
        }
    }

    /// Read `image`: in this process first, then in a fresh process.
    ///
    /// The read in this process goes through `VisionReadGate`, which waits
    /// for it at most `ocrReadTimeoutSeconds`. A read still compiling Vision's
    /// model, or parked on a stuck compiler service (GitHub #103), holds every
    /// other read of this process behind it, so past the bound, or while an
    /// earlier read still runs, the frame is read in a fresh process instead,
    /// at the fast level when that level reads one of the requested languages:
    /// a fast read compiles no model and answers in a fraction of a second.
    ///
    /// The first attempt can fail while the Neural Engine compiles its
    /// precompiled model — an `e5rtError` from that path takes the whole request
    /// down even though the same image succeeds moments later. A plain retry
    /// covers the transient case; pinning the compute device to the CPU covers a
    /// machine where that path stays broken, at the cost of speed.
    ///
    /// None of that helps once the compiled model this process loaded has been
    /// removed from its cache (`~/Library/Caches/<process name>/com.apple.e5rt.e5bundlecache`):
    /// every request in the process then fails with the same `e5rtError` within
    /// milliseconds, whatever the device or handler, while a new process reads
    /// the same image normally (carnet#90, measured on macOS 27.2.1). A
    /// different build compiling into the same folder removes it
    /// (carnet#128), which `VisionModelCacheIsolation` prevents by giving each
    /// build its own folder; a cache cleared by hand still does. A
    /// long-running server would stay blind, so the last step reads the image
    /// in a fresh process.
    private func perform(on image: CGImage) throws -> [RecognizedTextLine] {
        let level = OCRLevel.configured
        // A read already running is waited for briefly: a healthy one ends
        // within the grace, a parked one does not. A process with no binary to
        // start a fresh read in (a test host) has nowhere to turn: it waits
        // for a running read, then for its own, as long as a compile may take.
        let canReadElsewhere = FreshProcessTextReader.executablePath != nil
        let bound = canReadElsewhere
            ? EnvConfig.ocrReadTimeoutSeconds : TimingConstants.ocrAccurateCompileTimeoutSeconds
        _ = VisionReadGate.shared.waitUntilIdle(
            atMost: canReadElsewhere ? TimingConstants.ocrBusyGraceSeconds : bound)
        let outcome = VisionReadGate.shared.run(waitingAtMost: bound) {
            try inProcessLines(in: image, level: level)
        }
        return try Self.read(image, level: level, outcome: outcome,
                             fastLevelMisses: Self.languagesFastMisses(),
                             freshProcess: freshProcessReader, report: .shared)
    }

    /// The lines `outcome` holds, or the lines a fresh process reads when the
    /// read in this process failed, timed out or could not start. The fresh
    /// read is at `.fast` unless that level reads none of the requested
    /// languages (`fastLevelMisses` is nil). When the fresh read fails too,
    /// the in-process error is the one reported. `report` learns the level
    /// that produced the lines and why it was not `level`.
    static func read(_ image: CGImage, level: OCRLevel, outcome: VisionReadGate.Outcome<[RecognizedTextLine]>,
                     fastLevelMisses: [String]?,
                     freshProcess: (CGImage, OCRLevel) throws -> [RecognizedTextLine],
                     report: VisionReadReport) throws -> [RecognizedTextLine] {
        let reason: String
        let inProcessError: any Error
        switch outcome {
        case .finished(.success(let lines)):
            report.record(level: level, fallback: nil)
            return lines
        case .finished(.failure(let error)):
            reason = "the \(level.rawValue) read in this process failed (\(error))"
            inProcessError = error
        case .timedOut(let seconds):
            reason = "the \(level.rawValue) read took longer than \(Int(seconds)) s"
            inProcessError = TextRecognitionError.unanswered(reason: reason)
        case .busy(let runningFor):
            reason = "an earlier \(level.rawValue) read has been running for \(Int(runningFor)) s"
            inProcessError = TextRecognitionError.unanswered(reason: reason)
        }
        let freshLevel: OCRLevel = level == .accurate && fastLevelMisses != nil ? .fast : level
        var fallback = reason
        if freshLevel != level, let missed = fastLevelMisses, !missed.isEmpty {
            fallback += "; the fast level does not read \(missed.joined(separator: ", "))"
        }
        DebugLog.persist("OCR", "\(fallback): reading in a fresh process at \(freshLevel.rawValue)")
        do {
            let lines = try freshProcess(image, freshLevel)
            report.record(level: freshLevel, fallback: fallback)
            return lines
        } catch {
            DebugLog.persist("OCR", "fresh-process read failed (\(error))")
            throw inProcessError
        }
    }

    /// The requested languages the fast level does not read, or nil when it
    /// reads none of them, so a fast read would be of no use.
    static func languagesFastMisses() -> [String]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        guard let supported = try? request.supportedRecognitionLanguages() else { return nil }
        return fastLevelMisses(requested: requestedLanguages(), fastSupported: supported)
    }

    /// The codes in `requested` that `fastSupported` has no match for, or nil
    /// when it matches none of them.
    static func fastLevelMisses(requested: [String], fastSupported: [String]) -> [String]? {
        let missed = OCRLanguageResolver.unmatched(requested: requested, supported: fastSupported)
        return missed.count == requested.count ? nil : missed
    }

    /// The languages a read asks for: `ocrLanguages`, or the Mac's preferred
    /// languages then English.
    private static func requestedLanguages() -> [String] {
        EnvConfig.ocrLanguages ?? OCRLanguageResolver.defaultRequest(preferred: Locale.preferredLanguages)
    }

    /// Read `image` in this process at `level`: an attempt, a retry, then on the CPU.
    ///
    /// - Throws: `TextRecognitionError.visionRequestFailed` when all three fail.
    func inProcessLines(in image: CGImage, level: OCRLevel) throws -> [RecognizedTextLine] {
        do {
            return try attempt(on: image, cpuOnly: false, level: level)
        } catch {
            DebugLog.persist("OCR", "Vision attempt failed (\(error)) — retrying")
        }

        do {
            return try attempt(on: image, cpuOnly: false, level: level)
        } catch {
            DebugLog.persist("OCR", "Vision retry failed (\(error)) — falling back to CPU")
        }

        do {
            return try attempt(on: image, cpuOnly: true, level: level)
        } catch {
            DebugLog.persist("OCR", "Vision CPU fallback failed (\(error))")
            throw TextRecognitionError.visionRequestFailed(underlying: error)
        }
    }

    /// One Vision pass over `image` at `level`, optionally forced onto the CPU.
    private func attempt(on image: CGImage, cpuOnly: Bool, level: OCRLevel) throws -> [RecognizedTextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level.vision
        request.usesLanguageCorrection = EnvConfig.ocrLanguageCorrection
        request.recognitionLanguages = try recognitionLanguages(for: request)
        if cpuOnly {
            pinToCPU(request)
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return RecognizedTextLine(text: candidate.string, boundingBox: observation.boundingBox,
                                      confidence: candidate.confidence)
        }
    }

    /// The configured `ocrLanguages`, or the Mac's preferred languages then
    /// English, each matched to a code `request` supports at its level.
    private func recognitionLanguages(for request: VNRecognizeTextRequest) throws -> [String] {
        let requested = Self.requestedLanguages()
        let supported = try request.supportedRecognitionLanguages()
        let unmatched = OCRLanguageResolver.unmatched(requested: requested, supported: supported)
        if !unmatched.isEmpty {
            DebugLog.log("OCR", "Vision does not read \(unmatched); requesting the rest")
        }
        return OCRLanguageResolver.resolve(requested: requested, supported: supported)
    }

    /// Route every stage of `request` to the CPU, where the device offers one.
    ///
    /// Best-effort: a stage with no CPU device listed keeps its default, and a
    /// machine that cannot report its devices at all simply runs unpinned —
    /// either way the attempt still happens and any failure surfaces normally.
    private func pinToCPU(_ request: VNRequest) {
        guard let stages = try? request.supportedComputeStageDevices else { return }
        for (stage, devices) in stages {
            for device in devices {
                if case .cpu = device {
                    request.setComputeDevice(device, for: stage)
                    break
                }
            }
        }
    }
}

/// One line of text Vision read: its string, its normalized bounding box
/// (origin bottom-left, as Vision reports it) and its confidence. Codable so a
/// fresh process can hand its lines back (`recognize-text`).
struct RecognizedTextLine: Codable, Equatable, Sendable {
    let text: String
    let boundingBox: CGRect
    let confidence: Float
}

/// A Vision text-recognition level.
enum OCRLevel: String, Sendable, CaseIterable {
    case fast
    case accurate

    /// The level `ocrRecognitionLevel` names; anything but "fast" is accurate.
    static var configured: OCRLevel {
        EnvConfig.ocrRecognitionLevel == OCRLevel.fast.rawValue ? .fast : .accurate
    }

    var vision: VNRequestTextRecognitionLevel {
        switch self {
        case .fast: return .fast
        case .accurate: return .accurate
        }
    }
}

/// The level the latest text read used, and why it was not the configured
/// one, for replies (`describe_screen`'s `_meta`, `check_health`).
final class VisionReadReport: @unchecked Sendable {

    /// The report every read of this process writes.
    static let shared = VisionReadReport()

    /// One read as a reply reports it.
    struct Reading: Equatable, Sendable {
        /// How many reads this process had made, this one included.
        let number: Int
        /// The level the lines came from.
        let level: OCRLevel
        /// Why the lines came from a fresh process, or nil when they did not.
        let fallback: String?
    }

    private let lock = NSLock()
    private var latestReading: Reading?

    /// The latest read, or nil before the first one.
    var latest: Reading? { lock.withLock { latestReading } }

    func record(level: OCRLevel, fallback: String?) {
        lock.withLock {
            latestReading = Reading(number: (latestReading?.number ?? 0) + 1, level: level, fallback: fallback)
        }
    }

    /// The read recorded after `earlier`, or nil when none was: a caller takes
    /// `latest` before reading and passes it here after.
    func reading(after earlier: Reading?) -> Reading? {
        guard let current = latest, current.number != earlier?.number else { return nil }
        return current
    }
}
