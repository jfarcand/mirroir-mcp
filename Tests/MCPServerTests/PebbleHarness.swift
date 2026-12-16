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
// ABOUTME: Runs Pebble, Let's Encrypt's test ACME authority, on loopback for the end-to-end issuance tests.
// ABOUTME: Its validator really dials the device: no mock DNS server, no PEBBLE_VA_ALWAYS_VALID; names are *.localhost.

import Darwin
import Foundation
import XCTest

/// One Pebble process, its API certificate from the test CA, and its log.
final class PebbleHarness {

    /// The variable naming the directory that holds the pinned `pebble` binary (scripts/ci/install-pebble.sh).
    static let directoryVariable = "MIRROIR_PEBBLE_DIR"
    /// The variable naming the device hostname the install script set up.
    static let hostnameVariable = "MIRROIR_PEBBLE_HOSTNAME"

    enum HarnessError: Error, CustomStringConvertible {
        case binaryMissing(String)
        case didNotListen(String)

        var description: String {
            switch self {
            case .binaryMissing(let detail):
                return "Pebble is not installed (\(detail)). Run scripts/ci/install-pebble.sh and export "
                    + "\(PebbleHarness.directoryVariable) and \(PebbleHarness.hostnameVariable) as it prints."
            case .didNotListen(let log): return "Pebble did not start listening. Its log:\n\(log)"
            }
        }
    }

    let certificates: TLSTestCertificates
    let directoryURL: URL
    let managementPort: UInt16
    private let process = Process()
    private let logPath: String

    /// Start Pebble with its TLS-ALPN-01 validator dialling `tlsPort` on the resolved address of each name.
    init(tlsPort: UInt16) throws {
        let binary = try Self.binary()
        certificates = try TLSTestCertificates()
        try certificates.makeChain()
        let apiPort = try Self.freePort()
        managementPort = try Self.freePort()
        let httpPort = try Self.freePort()
        let config = """
        {"pebble": {"listenAddress": "127.0.0.1:\(apiPort)", "managementListenAddress": "127.0.0.1:\(managementPort)",
          "certificate": "\(certificates.path("fullchain.pem"))", "privateKey": "\(certificates.path("leaf.key"))",
          "httpPort": \(httpPort), "tlsPort": \(tlsPort), "ocspResponderURL": "",
          "externalAccountBindingRequired": false}}
        """
        try certificates.write("pebble.json", config)
        logPath = certificates.path("pebble.log")
        FileManager.default.createFile(atPath: logPath, contents: nil)
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["-config", certificates.path("pebble.json")]
        // No sleep before validation, so the test runs in seconds; nonce rejection and
        // authorization reuse keep their defaults, so the client's retry and reuse paths run.
        var environment = ProcessInfo.processInfo.environment
        environment["PEBBLE_VA_NOSLEEP"] = "1"
        environment.removeValue(forKey: "PEBBLE_VA_ALWAYS_VALID")
        process.environment = environment
        let log = try FileHandle(forWritingTo: URL(fileURLWithPath: logPath))
        process.standardOutput = log
        process.standardError = log
        try process.run()
        guard let url = URL(string: "https://127.0.0.1:\(apiPort)/dir") else { throw HarnessError.didNotListen("") }
        directoryURL = url
        guard Self.waitForListener(port: apiPort) else {
            stop()
            throw HarnessError.didNotListen(self.log)
        }
    }

    /// The test CA Pebble's API certificate chains to.
    var trustedCAFile: String { certificates.path("root.pem") }

    var log: String { (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? "" }

    func stop() {
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
    }

    /// The device name the issuance test orders a certificate for: a `*.localhost` name the
    /// install script makes sure resolves to `::1` (RFC 6761 on macOS, the runner's hosts file on CI).
    static func deviceHostname() throws -> String {
        guard let name = ProcessInfo.processInfo.environment[hostnameVariable], !name.isEmpty else {
            throw HarnessError.binaryMissing("\(hostnameVariable) is not set")
        }
        return name
    }

    /// Pebble's binary, from the directory the install script names.
    static func binary() throws -> String {
        guard let directory = ProcessInfo.processInfo.environment[directoryVariable], !directory.isEmpty else {
            throw HarnessError.binaryMissing("\(directoryVariable) is not set")
        }
        let path = directory + "/pebble"
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw HarnessError.binaryMissing("no executable at \(path)")
        }
        return path
    }

    /// A TCP port free on loopback at the time of asking.
    static func freePort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw CocoaError(.featureUnsupported) }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard bound else { throw CocoaError(.featureUnsupported) }
        return UInt16(bigEndian: address.sin_port)
    }

    private static func waitForListener(port: UInt16) -> Bool {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            address.sin_port = port.bigEndian
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
            close(descriptor)
            if connected { return true }
            usleep(100_000)
        }
        return false
    }
}
