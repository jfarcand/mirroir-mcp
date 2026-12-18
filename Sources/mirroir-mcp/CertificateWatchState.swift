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
// ABOUTME: What the certificate watch keeps in ~/.mirroir-mcp/relay/certificate-watch.json (0600): the cursor in the logs,
// ABOUTME: the last check and error, the alarms with the owner's answer, and the keys the owner accepted. Survives restarts.

import Foundation

/// A certificate for the relay hostname that this Mac did not order, as the watch found it.
struct CertificateAlarm: Codable, Equatable, Sendable {
    /// Cert Spotter's identifier of the issuance.
    let id: String
    let certSHA256: String
    let pubkeySHA256: String
    let dnsNames: [String]
    let notBefore: Date
    let notAfter: Date
    let detectedAt: Date
    /// When the owner accepted it as theirs (`relay trust-certificate`); nil while it holds the tunnel off.
    var trustedAt: Date?

    init(_ issuance: CertificateWatchPolicy.Issuance, detectedAt: Date) {
        id = issuance.id
        certSHA256 = issuance.certSHA256
        pubkeySHA256 = issuance.pubkeySHA256
        dnsNames = issuance.dnsNames
        notBefore = issuance.notBefore
        notAfter = issuance.notAfter
        self.detectedAt = detectedAt
    }
}

/// The certificate watch's record for one hostname.
struct CertificateWatchState: Codable, Equatable, Sendable {
    var hostname: String
    /// The identifier of the last issuance read; the next check asks for those after it.
    var cursor: String?
    /// Whether a check has read a reply from the logs. Only the check before it excuses certificates logged
    /// before the watch existed.
    var firstCheckDone = false
    var lastCheckedAt: Date?
    var lastError: String?
    var lastErrorAt: Date?
    var alarms: [CertificateAlarm] = []
    /// SPKI SHA-256s of keys whose certificates the owner accepted.
    var trustedKeys: [String] = []

    static let fileName = "certificate-watch.json"
    /// The lock every writer of the record holds across its read-modify-write: serve's watch and the CLI.
    static let lockFileName = "certificate-watch.lock"

    init(hostname: String) {
        self.hostname = hostname
    }

    static func path(in directory: String) -> String {
        directory + "/" + fileName
    }

    static func lockPath(in directory: String) -> String {
        directory + "/" + lockFileName
    }

    /// Load the record for `hostname`, change it with `body` and save it, holding the record's lock throughout,
    /// so a write from another process between the read and the save is never lost.
    ///
    /// - Throws: `FileLock.Unavailable`, whatever `body` throws, or the record's write error.
    static func update<Result>(hostname: String, in directory: String,
                               _ body: (inout CertificateWatchState) throws -> Result) throws -> Result {
        try withLock(in: directory) {
            var state = load(hostname: hostname, from: directory)
            let result = try body(&state)
            try state.save(to: directory)
            return result
        }
    }

    /// Save this record merged with what is on disk, holding the record's lock: what another writer saved since
    /// this one was read (an owner's answer, an accepted key) is kept.
    ///
    /// - Throws: `FileLock.Unavailable` or the record's write error.
    func saveMerged(to directory: String) throws {
        try Self.withLock(in: directory) {
            try merged(with: Self.load(from: directory)).save(to: directory)
        }
    }

    private static func withLock<Result>(in directory: String, _ body: () throws -> Result) throws -> Result {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: NSNumber(value: PrivateFile.directoryMode)])
        return try FileLock.withExclusiveLock(at: lockPath(in: directory), body)
    }

    /// The alarms the owner has not answered.
    var openAlarms: [CertificateAlarm] {
        alarms.filter { $0.trustedAt == nil }
    }

    /// Whether an alarm holds the relay tunnel off.
    var holdsTunnelOff: Bool {
        !openAlarms.isEmpty
    }

    /// The record in `directory`, whatever hostname it is for; nil when there is none or it cannot be trusted or read.
    static func load(from directory: String) -> CertificateWatchState? {
        guard let text = try? PrivateFile.load(path: path(in: directory), minimumLength: 1) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(CertificateWatchState.self, from: Data(text.utf8))
    }

    /// The record for `hostname` in `directory`; a fresh one when there is none or it is another hostname's,
    /// as after enrolling again with a new hostname.
    static func load(hostname: String, from directory: String) -> CertificateWatchState {
        guard let state = load(from: directory), state.hostname.lowercased() == hostname.lowercased() else {
            return CertificateWatchState(hostname: hostname)
        }
        return state
    }

    /// Replace the record in `directory`, atomically, mode 0600.
    ///
    /// - Throws: whatever `PrivateFile.replace` throws.
    func save(to directory: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        try PrivateFile.replace(path: Self.path(in: directory), data: try encoder.encode(self))
    }

    /// This record with what another writer put on disk since it was read: an owner's answer to an alarm
    /// and the keys accepted are never lost to a check that read the file before them.
    func merged(with disk: CertificateWatchState?) -> CertificateWatchState {
        guard let disk, disk.hostname.lowercased() == hostname.lowercased() else { return self }
        var merged = self
        for (index, alarm) in merged.alarms.enumerated() where alarm.trustedAt == nil {
            merged.alarms[index].trustedAt = disk.alarms.first { $0.id == alarm.id }?.trustedAt
        }
        for alarm in disk.alarms where !merged.alarms.contains(where: { $0.id == alarm.id }) {
            merged.alarms.append(alarm)
        }
        for key in disk.trustedKeys where !merged.trustedKeys.contains(key) {
            merged.trustedKeys.append(key)
        }
        return merged
    }
}
