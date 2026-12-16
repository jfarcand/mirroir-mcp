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
// ABOUTME: Tests for the ACME settings of serve --relay (flags, defaults, refusals, install-agent pass-through)
// ABOUTME: and for what relay status and doctor say about the relay hostname's certificate.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class RelayCertificateSettingsTests: XCTestCase {

    private let publicURL = ["--public-url", "https://k7q2m4xw3nbv5hty.relay.example", "--relay"]

    func testTheDefaultsAgreeToNothingAndUseLetsEncrypt() {
        XCTAssertFalse(EnvConfig.acmeAgreeTOS)
        XCTAssertEqual(EnvConfig.acmeDirectoryURL, "https://acme-v02.api.letsencrypt.org/directory")
        XCTAssertEqual(EnvConfig.acmeContactEmail, "")
        XCTAssertEqual(EnvConfig.acmeCAFile, "")
        XCTAssertTrue(EnvConfig.formattedConfigDump().contains("acmeAgreeTOS"))
    }

    func testWithoutAgreementServeLeavesTheCertificateToTheUser() throws {
        XCTAssertNil(try ServeCommand.parseArguments(publicURL).relay?.certificate)
    }

    func testAgreeingTurnsACMEOnWithTheGivenSettings() throws {
        let relay = try ServeCommand.parseArguments(publicURL + [
            "--acme-agree-tos", "--acme-directory", "https://127.0.0.1:14000/dir", "--acme-email", "me@example.com",
            "--acme-ca-file", "/tmp/pebble-root.pem"]).relay
        XCTAssertEqual(relay?.certificate, ACMECertificateManager.Options(
            directoryURL: "https://127.0.0.1:14000/dir", contact: "me@example.com", caFile: "/tmp/pebble-root.pem"))
        let defaults = try ServeCommand.parseArguments(publicURL + ["--acme-agree-tos"]).relay?.certificate
        XCTAssertEqual(defaults, .init(directoryURL: EnvConfig.letsEncryptDirectoryURL, contact: nil, caFile: nil))
    }

    func testACMESettingsWithoutAgreementOrRelayAreRefused() {
        XCTAssertThrowsError(try ServeCommand.parseArguments(publicURL + ["--acme-email", "me@example.com"])) {
            XCTAssertEqual($0 as? ServeArgumentError, .acmeOptionWithoutAgreement("--acme-email"))
        }
        XCTAssertThrowsError(try ServeCommand.parseArguments(
            ["--public-url", "https://phone.example.com", "--acme-agree-tos"])) {
            XCTAssertEqual($0 as? ServeArgumentError, .relayOptionWithoutRelay("--acme-agree-tos"))
        }
        XCTAssertThrowsError(try ServeCommand.parseArguments(
            publicURL + ["--acme-agree-tos", "--acme-directory", "http://acme.test/dir"]))
    }

    func testInstallAgentPassesTheACMESettingsThrough() throws {
        let options = RelayServe.Options(caFile: nil, certificate: .init(
            directoryURL: "https://acme.test/dir", contact: "me@example.com", caFile: "/tmp/ca.pem"))
        let arguments = InstallAgentCommand.relayArguments(options)
        XCTAssertEqual(arguments, ["--relay", "--acme-agree-tos", "--acme-directory", "https://acme.test/dir",
                                   "--acme-email", "me@example.com", "--acme-ca-file", "/tmp/ca.pem"])
        let parsed = try InstallAgentCommand.parseArguments(
            ["--public-url", "https://k7q2m4xw3nbv5hty.relay.example"] + arguments)
        XCTAssertEqual(parsed.relay, options)
    }

    // MARK: - Status and doctor

    private let host = "localhost"

    private func temporaryDirectory() throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return path
    }

    func testAMissingCertificateFailsUnlessACMEManagesIt() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/fullchain.pem"
        let unmanaged = RelayCertificateReport.facts(certificatePath: path, hostname: host,
                                                     stateDirectory: directory, now: Date())
        XCTAssertEqual(unmanaged.certificate, .absent)
        let check = RelayCertificateReport.check(unmanaged, certificatePath: path, hostname: host, now: Date())
        XCTAssertEqual(check.status, .failed)
        XCTAssertTrue(check.detail.contains("ACME: off"), check.detail)

        var state = ACMEState(directory: "https://acme.test/dir", hostname: host)
        state.lastError = "validation failed: unauthorized"
        state.lastErrorAt = Date()
        state.nextAttempt = Date() + 900
        try state.save(to: directory)
        let managed = RelayCertificateReport.facts(certificatePath: path, hostname: host,
                                                   stateDirectory: directory, now: Date())
        let lines = RelayCertificateReport.lines(managed, certificatePath: path, hostname: host, now: Date())
        XCTAssertTrue(lines.contains { $0.hasPrefix("Last ACME error: validation failed: unauthorized") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("Next ACME attempt: ") }, "\(lines)")
        XCTAssertEqual(RelayCertificateReport.check(managed, certificatePath: path, hostname: host, now: Date()).status,
                       .warned)
    }

    func testAValidCertificateReportsItsExpiryAndPasses() throws {
        let files = try TLSTestCertificates()
        defer { files.remove() }
        try files.makeChain()
        let path = files.path("fullchain.pem")
        let facts = RelayCertificateReport.facts(certificatePath: path, hostname: host,
                                                 stateDirectory: files.path("no-acme"), now: Date())
        guard case .valid = facts.certificate else { return XCTFail("\(facts.certificate)") }
        let lines = RelayCertificateReport.lines(facts, certificatePath: path, hostname: host, now: Date())
        XCTAssertTrue(lines[0].contains("expires"), lines[0])
        // Two days left is inside the warning window: doctor says so.
        XCTAssertEqual(RelayCertificateReport.check(facts, certificatePath: path, hostname: host, now: Date()).status,
                       .warned)
        let wrongName = RelayCertificateReport.facts(certificatePath: path, hostname: "other.example",
                                                     stateDirectory: files.path("no-acme"), now: Date())
        XCTAssertEqual(wrongName.certificate, .wrongName)
        let later = RelayCertificateReport.facts(certificatePath: path, hostname: host,
                                                 stateDirectory: files.path("no-acme"), now: Date() + 10 * 86_400)
        guard case .expired = later.certificate else { return XCTFail("\(later.certificate)") }
    }
}
