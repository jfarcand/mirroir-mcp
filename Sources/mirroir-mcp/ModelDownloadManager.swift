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
// ABOUTME: Downloads, compiles, and caches YOLO CoreML models for element detection.
// ABOUTME: Resolves model URL from local path override, cache directory, or remote download.

import CoreML
import CryptoKit
import Foundation
import HelperLib

/// Resolves a compiled CoreML model (.mlmodelc) URL for the YOLO element detector.
///
/// Resolution order:
/// 1. `EnvConfig.yoloModelPath` — explicit local path (if set and exists)
/// 2. Cached model in `~/.mirroir-mcp/models/` — previously downloaded and compiled
/// 3. `EnvConfig.yoloModelURL` — download, compile if needed, and cache
///
/// All errors are logged via `DebugLog` and result in `nil` (graceful fallback).
enum ModelDownloadManager {

    /// Directory for cached compiled models.
    static var modelsDirectory: String {
        PermissionPolicy.globalConfigDir + "/models"
    }

    /// Resolve the YOLO model URL, downloading and compiling if necessary.
    ///
    /// - Returns: URL to a compiled `.mlmodelc` directory, or `nil` if unavailable.
    static func resolveModelURL() -> URL? {
        // 1. Explicit local path override
        let explicitPath = EnvConfig.yoloModelPath
        if !explicitPath.isEmpty {
            let url = URL(fileURLWithPath: (explicitPath as NSString).expandingTildeInPath)
            if FileManager.default.fileExists(atPath: url.path) {
                DebugLog.log("YOLO", "Using explicit model path: \(url.path)")
                return url
            }
            DebugLog.persist("YOLO", "Explicit model path does not exist: \(explicitPath)")
            return nil
        }

        // 2. Check cache directory for an existing compiled model
        let modelsDir = modelsDirectory
        if let cachedURL = findCachedModel(in: modelsDir) {
            DebugLog.log("YOLO", "Using cached model: \(cachedURL.lastPathComponent)")
            return cachedURL
        }

        // 3. Download from URL
        let remoteURL = EnvConfig.yoloModelURL
        guard !remoteURL.isEmpty, let sourceURL = URL(string: remoteURL) else {
            return nil
        }
        let pinnedDigest = EnvConfig.yoloModelSHA256
        if let refusal = downloadRefusal(sourceURL, sha256: pinnedDigest) {
            DebugLog.persist("YOLO", "Model not downloaded: \(refusal)")
            return nil
        }

        DebugLog.persist("YOLO", "Downloading model from \(remoteURL)...")
        ensureModelsDirectory()

        let fileName = sourceURL.lastPathComponent
        let downloadDest = URL(fileURLWithPath: modelsDir).appendingPathComponent(fileName)

        guard downloadModel(from: sourceURL, to: downloadDest) else {
            return nil
        }
        if let mismatch = digestMismatch(of: downloadDest, expected: pinnedDigest) {
            DebugLog.persist("YOLO", "Model discarded: \(mismatch)")
            try? FileManager.default.removeItem(at: downloadDest)
            return nil
        }

        // If downloaded file is already a .mlmodelc directory, use it directly
        if downloadDest.pathExtension == "mlmodelc" {
            DebugLog.persist("YOLO", "Model ready: \(downloadDest.lastPathComponent)")
            return downloadDest
        }

        // Otherwise compile the .mlmodel to .mlmodelc
        return compileModel(at: downloadDest)
    }

    // MARK: - Internal Helpers

    /// The model file kinds a download may be.
    static let modelExtensions: Set<String> = ["mlmodel", "mlmodelc"]

    /// Why `source` is not downloaded, or nil. Only https, and only with the
    /// file's SHA-256 pinned: the model runs on every screen read, so neither
    /// the network nor the host may swap it. Its last path component becomes
    /// the cached file's name, so it must be a model file's name, never `..`
    /// or one that leaves the models directory.
    static func downloadRefusal(_ source: URL, sha256: String) -> String? {
        guard source.scheme?.lowercased() == "https" else {
            return "\(source.absoluteString) is not an https URL"
        }
        guard normalizedDigest(sha256) != nil else {
            return "yoloModelSHA256 must be the file's SHA-256 (64 hex digits) to download \(source.absoluteString)"
        }
        let name = source.lastPathComponent
        guard !name.hasPrefix("."), !name.contains("/"),
              modelExtensions.contains((name as NSString).pathExtension.lowercased()) else {
            return "\(source.absoluteString) does not name a .mlmodel or .mlmodelc file"
        }
        return nil
    }

    /// The digest as 64 lowercase hex digits, or nil when it is not one.
    static func normalizedDigest(_ digest: String) -> String? {
        let hex = digest.trimmingCharacters(in: .whitespaces).lowercased()
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        return hex
    }

    /// Why the file at `file` is not the pinned model, or nil when its SHA-256
    /// is `expected`. Read in chunks: a model is tens of megabytes.
    static func digestMismatch(of file: URL, expected: String) -> String? {
        guard let pinned = normalizedDigest(expected) else { return "no SHA-256 is pinned" }
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            return "\(file.lastPathComponent) cannot be read"
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: digestChunkBytes), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return actual == pinned ? nil : "\(file.lastPathComponent) has SHA-256 \(actual), expected \(pinned)"
    }

    /// Bytes hashed per read.
    static let digestChunkBytes = 1 << 20

    /// Find an existing `.mlmodelc` directory in the models cache.
    static func findCachedModel(in directory: String) -> URL? {
        let dirURL = URL(fileURLWithPath: directory)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: nil
        ) else {
            return nil
        }
        return contents.first { $0.pathExtension == "mlmodelc" }
    }

    /// Download a file synchronously from a remote URL.
    ///
    /// - Returns: `true` if download succeeded and file was saved.
    static func downloadModel(from source: URL, to destination: URL) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        // Safe: semaphore.wait() below guarantees the closure completes before we read.
        nonisolated(unsafe) var success = false

        let task = URLSession.shared.downloadTask(with: source) { tempURL, response, error in
            defer { semaphore.signal() }

            if let error = error {
                DebugLog.persist("YOLO", "Download failed: \(error.localizedDescription)")
                return
            }

            guard let httpResponse = response as? HTTPURLResponse,
                  (200..<300).contains(httpResponse.statusCode)
            else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                DebugLog.persist("YOLO", "Download failed with HTTP \(code)")
                return
            }

            guard let tempURL = tempURL else {
                DebugLog.persist("YOLO", "Download returned no file")
                return
            }

            do {
                // Remove existing file if present to avoid copy errors
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: tempURL, to: destination)
                success = true
            } catch {
                DebugLog.persist("YOLO", "Failed to save downloaded model: \(error.localizedDescription)")
            }
        }
        task.resume()
        semaphore.wait()

        return success
    }

    /// Compile a `.mlmodel` file into a `.mlmodelc` directory and save it to the models cache.
    ///
    /// - Returns: URL to the compiled `.mlmodelc`, or `nil` on failure.
    static func compileModel(at sourceURL: URL) -> URL? {
        do {
            let compiledURL = try MLModel.compileModel(at: sourceURL)
            let destURL = URL(fileURLWithPath: modelsDirectory)
                .appendingPathComponent(sourceURL.deletingPathExtension().lastPathComponent + ".mlmodelc")

            // Move compiled model from temp location to cache
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: compiledURL, to: destURL)

            // Clean up the temporary compiled model
            try? FileManager.default.removeItem(at: compiledURL)

            // Clean up the source .mlmodel since we have the compiled version
            try? FileManager.default.removeItem(at: sourceURL)

            DebugLog.persist("YOLO", "Model compiled: \(destURL.lastPathComponent)")
            return destURL
        } catch {
            DebugLog.persist("YOLO", "Model compilation failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Create the models cache directory if it doesn't exist.
    static func ensureModelsDirectory() {
        try? FileManager.default.createDirectory(
            atPath: modelsDirectory,
            withIntermediateDirectories: true
        )
    }
}
