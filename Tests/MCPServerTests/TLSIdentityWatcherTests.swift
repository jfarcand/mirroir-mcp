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
// ABOUTME: Tests the certificate watcher: a renewed pair is loaded and handed over, a broken or wrong one is logged and
// ABOUTME: the served identity kept, and a certificate near expiry is warned about once per day left.

import os
import XCTest
@testable import mirroir_mcp

final class TLSIdentityWatcherTests: XCTestCase {

    private var fixtures: [TLSTestCertificates] = []
    private var directory = ""
    private let logged = OSAllocatedUnfairLock(initialState: [String]())
    private let reloaded = OSAllocatedUnfairLock(initialState: [Data]())

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "tls-watch-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    override func tearDown() {
        fixtures.forEach { $0.remove() }
        try? FileManager.default.removeItem(atPath: directory)
    }

    private var certificate: String { directory + "/fullchain.pem" }
    private var key: String { directory + "/privkey.pem" }

    private func chain(_ subjectAltName: String = "DNS:localhost,IP:127.0.0.1") throws -> TLSTestCertificates {
        let files = try TLSTestCertificates()
        fixtures.append(files)
        try files.makeChain(subjectAltName: subjectAltName)
        return files
    }

    /// Install `files` where the watcher looks, as a deploy hook does: new files renamed into place.
    private func install(_ files: TLSTestCertificates) throws {
        for (source, target) in [("fullchain.pem", certificate), ("leaf.key", key)] {
            let staged = target + ".new"
            try? FileManager.default.removeItem(atPath: staged)
            try FileManager.default.copyItem(atPath: files.path(source), toPath: staged)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged)
            guard rename(staged, target) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private func watcher(now: Date = Date()) -> TLSIdentityWatcher {
        TLSIdentityWatcher(
            certificatePath: certificate, keyPath: key, host: "localhost", interval: 3_600,
            now: { now }, log: { [logged] line in logged.withLock { $0.append(line) } },
            onReload: { [reloaded] identity in reloaded.withLock { $0.append(SecCertificateCopyData(identity.leaf) as Data) } })
    }

    private func served() throws -> TLSIdentity {
        try TLSIdentityLoader.load(certificatePath: certificate, keyPath: key)
    }

    func testUnchangedFilesAreLeftAlone() throws {
        try install(try chain())
        let watch = watcher()
        watch.start(serving: try served())
        defer { watch.stop() }
        XCTAssertEqual(watch.check(), .unchanged)
        XCTAssertTrue(reloaded.withLock { $0.isEmpty })
    }

    func testARenewedPairIsHandedOver() throws {
        try install(try chain())
        let watch = watcher()
        watch.start(serving: try served())
        defer { watch.stop() }
        let renewal = try chain()
        try install(renewal)
        XCTAssertEqual(watch.check(), .reloaded)
        let leaf = try TLSIdentityLoader.load(certificatePath: renewal.path("fullchain.pem"),
                                              keyPath: renewal.path("leaf.key")).leaf
        XCTAssertEqual(reloaded.withLock { $0 }, [SecCertificateCopyData(leaf) as Data])
        XCTAssertEqual(watch.check(), .unchanged, "the same files are not loaded twice")
    }

    /// A renewal replaces the key and the chain one after the other. A look that falls between
    /// the two sees a key and a certificate that do not belong together: nothing is handed over
    /// until both are new, whichever of the two is replaced first.
    func testAHalfInstalledRenewalIsNeverServed() throws {
        for keyFirst in [true, false] {
            try install(try chain())
            let watch = watcher()
            watch.start(serving: try served())
            defer { watch.stop() }
            reloaded.withLock { $0.removeAll() }
            let renewal = try chain()
            let newKey = try renewal.text("leaf.key")
            let newChain = try renewal.text("fullchain.pem")
            try ACMEStore.write(Data((keyFirst ? newKey : newChain).utf8), to: keyFirst ? key : certificate)
            guard case .kept = watch.check() else { return XCTFail("a mismatched pair was served (key first: \(keyFirst))") }
            XCTAssertTrue(reloaded.withLock { $0.isEmpty })
            try ACMEStore.write(Data((keyFirst ? newChain : newKey).utf8), to: keyFirst ? certificate : key)
            XCTAssertEqual(watch.check(), .reloaded, "the whole pair is served once both are in place")
            let leaf = try TLSIdentityLoader.load(certificatePath: renewal.path("fullchain.pem"),
                                                  keyPath: renewal.path("leaf.key")).leaf
            XCTAssertEqual(reloaded.withLock { $0 }, [SecCertificateCopyData(leaf) as Data])
        }
    }

    func testABrokenRenewalKeepsTheServedIdentity() throws {
        try install(try chain())
        let watch = watcher()
        watch.start(serving: try served())
        defer { watch.stop() }
        try Data("not a certificate".utf8).write(to: URL(fileURLWithPath: certificate))
        guard case .kept = watch.check() else { return XCTFail("a broken file must not be served") }
        XCTAssertTrue(reloaded.withLock { $0.isEmpty })
        XCTAssertTrue(logged.withLock { $0 }.contains { $0.contains("current certificate stays") })
    }

    func testACertificateForAnotherHostIsKeptOut() throws {
        try install(try chain())
        let watch = watcher()
        watch.start(serving: try served())
        defer { watch.stop() }
        try install(try chain("DNS:other.example.com"))
        XCTAssertEqual(watch.check(), .kept(TLSListener.ServeError.doesNotCover(host: "localhost").localizedDescription))
        XCTAssertTrue(reloaded.withLock { $0.isEmpty })
    }

    func testACertificateNearExpiryIsWarnedAboutOncePerDayLeft() throws {
        try install(try chain())
        let watch = watcher()
        watch.start(serving: try served())
        defer { watch.stop() }
        _ = watch.check()
        let warnings = logged.withLock { $0 }.filter { $0.contains("expires in") }
        XCTAssertEqual(warnings.count, 1, "\(warnings)")
    }

    func testTheFileStampSeesAReplacement() throws {
        try install(try chain())
        let before = TLSIdentityWatcher.FileStamp.of(certificate)
        XCTAssertNotNil(before)
        try install(try chain())
        XCTAssertNotEqual(TLSIdentityWatcher.FileStamp.of(certificate), before)
        XCTAssertNil(TLSIdentityWatcher.FileStamp.of(directory + "/absent"))
    }
}
