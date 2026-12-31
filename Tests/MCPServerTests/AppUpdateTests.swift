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
// ABOUTME: One-click updates against a real signed disk image on a local server: installed, tampered, older, broken.
// ABOUTME: The app inside is a small script that notes how it is run; the key is made for the test.

import CryptoKit
import Foundation
import XCTest
@testable import mirroir_mcp

final class AppUpdateTests: XCTestCase {

    private static let version = "9.1.0"
    private static let key = Curve25519.Signing.PrivateKey()
    /// Where the app in the image notes its calls and reads the status it exits with.
    private static let notes = FileManager.default.temporaryDirectory
        .appendingPathComponent("app-update-notes-\(UUID().uuidString)")
    /// One image for the class: hdiutil takes five seconds to make any image.
    private static let image = Result { try makeImage() }
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory())
    private var app: String { folder.appendingPathComponent(AppUpdate.appName).path }
    private static var calls: String { notes.appendingPathComponent("calls").path }
    private static var status: String { notes.appendingPathComponent("status").path }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("app-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: Self.notes, withIntermediateDirectories: true)
        try "0".write(toFile: Self.status, atomically: true, encoding: .utf8)
        try Self.makeApp(at: app, version: "9.0.0")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.removeItem(at: Self.notes)
    }

    func testASignedReleaseReplacesTheAppAndItsAgent() throws {
        let image = try Self.image.get()
        XCTAssertNil(try update([Self.version: (image, try sign(image))], agent: ["--port", "8765"]).install(Self.version))
        XCTAssertEqual(try installedVersion(), Self.version)
        XCTAssertEqual(try String(contentsOfFile: Self.calls, encoding: .utf8),
                       "--version\ninstall-agent --port 8765 --start\n")
        try assertNothingLeft()
    }

    func testWithNoAgentNoneIsInstalled() throws {
        let image = try Self.image.get()
        XCTAssertNil(try update([Self.version: (image, try sign(image))], agent: nil).install(Self.version))
        XCTAssertEqual(try String(contentsOfFile: Self.calls, encoding: .utf8), "--version\n")
    }

    func testAnImageThatIsNotOursIsNeverOpened() throws {
        let image = try Self.image.get()
        let good = try sign(image)
        var changed = image
        changed[changed.count / 2] ^= 1
        let stranger = try Curve25519.Signing.PrivateKey().signature(for: image).base64EncodedData()
        for (served, signature) in [(changed, good), (image, stranger), (image, Data()), (image, Data("no".utf8))] {
            try assertRefused(update([Self.version: (served, signature)]), .notOurs)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: Self.calls), "nothing in it ran")
    }

    func testAnOlderReleaseServedAsTheNewestIsRefused() throws {
        let image = try Self.image.get()
        try assertRefused(update(["9.2.0": (image, try sign(image))]), .wrongContent("it is not mirroir 9.2.0"),
                          version: "9.2.0")
        for version in ["9.0.0", "8.9.9", "9.1", "../9.1.0", "9.1.0/../../x", ""] {
            try assertRefused(update([:]), .notNewer(version), version: version)
        }
    }

    func testAReleaseThatDoesNotStartOrIsNotThereLeavesTheAppAsItWas() throws {
        let image = try Self.image.get()
        try "3".write(toFile: Self.status, atomically: true, encoding: .utf8)
        try assertRefused(update([Self.version: (image, try sign(image))]),
                          .wrongContent("it does not start on this Mac (exit code 3)"))
        try assertRefused(update([:]), .download("mirroir.dmg answered HTTP 404"))
    }

    func testAnAppOnItsDiskImageIsNotUpdated() throws {
        let update = AppUpdate(appPath: "/Volumes/mirroir/mirroir.app") { nil }
        XCTAssertThrowsError(try update.install("99.0.0")) {
            XCTAssertEqual($0 as? MenuBarLoginItem.Failure, .notInstalled)
        }
    }

    func testTheAgentKeepsItsOptions() throws {
        let plist = folder.appendingPathComponent("agent.plist")
        XCTAssertNil(AppUpdate.agentOptions(plist: plist.path))
        let options = ["--port", "9000", "--viewer", "--public-url", "https://mac.example.test", "--public-port", "443",
                       "--tls-cert", "/c.pem", "--tls-key", "/k.pem", "--relay", "--acme-agree-tos"]
        func job(_ config: InstallAgentConfig) -> [String: Any] {
            InstallAgentCommand.plist(executable: "/x/mirroir serve", port: config.port, logPath: "/log",
                                      viewer: config.viewer, publicMode: config.publicMode, relay: config.relay)
        }
        let written = job(try InstallAgentCommand.parseArguments(options))
        try PropertyListSerialization.data(fromPropertyList: written, format: .xml, options: 0).write(to: plist)
        let read = try XCTUnwrap(AppUpdate.agentOptions(plist: plist.path))
        let again = job(try InstallAgentCommand.parseArguments(read + [InstallAgentCommand.startFlag]))
        XCTAssertEqual(again as NSDictionary, written as NSDictionary)
        XCTAssertTrue(Set(options).isSubset(of: read), "\(read)")
    }

    func testTheBuiltInKeyIsAKey() throws {
        let raw = try XCTUnwrap(Data(base64Encoded: AppUpdateKey.publicKey))
        XCTAssertNoThrow(try Curve25519.Signing.PublicKey(rawRepresentation: raw))
    }

    // MARK: - Helpers

    private func sign(_ image: Data) throws -> Data {
        try Self.key.signature(for: image).base64EncodedData()
    }

    private func update(_ releases: [String: (image: Data, signature: Data)], agent: [String]? = nil) throws -> AppUpdate {
        var files: [String: Data] = [:]
        for (version, release) in releases {
            files["/v\(version)/mirroir.dmg"] = release.image
            files["/v\(version)/mirroir.dmg.sig"] = release.signature
        }
        let server = try FileServer(files)
        addTeardownBlock { server.stop() }
        var update = AppUpdate(appPath: app) { agent }
        update.current = "9.0.0"
        update.publicKey = Self.key.publicKey.rawRepresentation.base64EncodedString()
        update.releases = "http://\(LoopbackListener.host):\(server.port)"
        return update
    }

    private func assertRefused(_ update: AppUpdate, _ failure: AppUpdate.Failure, version: String = version,
                               line: UInt = #line) throws {
        XCTAssertThrowsError(try update.install(version), line: line) {
            XCTAssertEqual($0 as? AppUpdate.Failure, failure, line: line)
        }
        XCTAssertEqual(try installedVersion(), "9.0.0", line: line)
        try assertNothingLeft(line: line)
    }

    /// No work folder, and so no image still mounted in one.
    private func assertNothingLeft(line: UInt = #line) throws {
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".mirroir-update") }
        XCTAssertEqual(left, [], line: line)
    }

    private func installedVersion() throws -> String? {
        NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String
    }

    private static func makeApp(at path: String, version: String) throws {
        let executable = ServeAppBundle.executablePath(in: path, spec: .menuBar)
        try FileManager.default.createDirectory(atPath: (executable as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try "#!/bin/sh\necho \"$*\" >> '\(calls)'\nexit \"$(cat '\(status)')\"\n".write(toFile: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable)
        let info = ServeAppBundle.infoPlist(version: version, spec: .menuBar)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: path + "/Contents/Info.plist"))
        try run("/usr/bin/codesign", ["--sign", "-", "--force", path])
    }

    private static func makeImage() throws -> Data {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("app-update-image-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let stage = work.appendingPathComponent("stage")
        let image = work.appendingPathComponent(AppUpdate.imageName)
        try makeApp(at: stage.appendingPathComponent(AppUpdate.appName).path, version: version)
        try run("/usr/bin/hdiutil", ["create", "-srcfolder", stage.path, "-fs", "APFS", "-format", "UDZO", image.path])
        return try Data(contentsOf: image)
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let outcome = ChildProcess.run(executable: URL(fileURLWithPath: tool), arguments: arguments, timeoutSeconds: 60)
        guard case .exited(0, _, _) = outcome else { throw ServeAppBundle.BuildError(message: "\(tool): \(outcome)") }
    }
}

/// Serves `files` by path over loopback HTTP, and 404 for any other path.
private final class FileServer: Sendable {
    private let listener: Int32
    private let files: [String: Data]
    let port: UInt16

    init(_ files: [String: Data]) throws {
        self.files = files
        listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr(LoopbackListener.host)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { [listener] pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && listen(listener, 8) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        guard bound else { throw POSIXError(.EADDRNOTAVAIL) }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                serve(client)
            }
        }
    }

    func stop() { close(listener) }

    private func serve(_ client: Int32) {
        let handle = FileHandle(fileDescriptor: client, closeOnDealloc: true)
        let request = String(decoding: handle.availableData, as: UTF8.self)
        let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let body = files[path]
        let head = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Length: \(body?.count ?? 0)\r\n"
            + "Connection: close\r\n\r\n"
        try? handle.write(contentsOf: Data(head.utf8) + (body ?? Data()))
    }
}
