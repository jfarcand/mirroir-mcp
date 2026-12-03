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
// ABOUTME: Tests doctor's public-mode checks with offline probes: off passes, and each prerequisite fails with its fix.
// ABOUTME: Also reads the installed agent's plist to find the public mode it runs.

import XCTest
@testable import mirroir_mcp

final class DoctorServeCheckTests: XCTestCase {

    private var directory = ""
    private var files: TLSTestCertificates!

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "doctor-serve-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        files = try TLSTestCertificates()
        try files.makeChain()
    }

    override func tearDown() {
        files?.remove()
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func options(_ url: String = "https://localhost") throws -> PublicServe.Options {
        PublicServe.Options(publicURL: try PublicURL(url), port: 443, certificatePath: files.path("fullchain.pem"),
                            keyPath: files.path("leaf.key"))
    }

    private func probe(addresses: [String], answers: Bool) -> DoctorServeCheck.Probe {
        DoctorServeCheck.Probe(resolve: { _ in addresses }, fetch: { _ in answers ? nil : "refused" })
    }

    private func check(_ checks: [DoctorCheck], _ suffix: String) throws -> DoctorCheck {
        try XCTUnwrap(checks.first { $0.name == DoctorServeCheck.name + suffix })
    }

    func testOffIsOnePassingLine() {
        let checks = DoctorServeCheck.checks(options: nil, oauthDirectory: directory, now: Date(),
                                             probe: probe(addresses: [], answers: false))
        XCTAssertEqual(checks.count, 1)
        XCTAssertEqual(checks.first?.status, .passed)
        XCTAssertTrue(checks.first?.detail.hasPrefix("off") ?? false)
    }

    func testEachPrerequisiteIsItsOwnLine() throws {
        let checks = DoctorServeCheck.checks(options: try options(), oauthDirectory: directory, now: Date(),
                                             probe: probe(addresses: ["127.0.0.1", "::1"], answers: false))
        XCTAssertEqual(try check(checks, " URL").status, .passed)
        let owner = try check(checks, " owner key")
        XCTAssertEqual(owner.status, .failed)
        XCTAssertTrue(owner.fixHint?.contains("auth owner-key") ?? false)
        let certificate = try check(checks, " certificate")
        XCTAssertEqual(certificate.status, .warned, "a private CA is not trusted by this Mac: \(certificate.detail)")
        XCTAssertTrue(certificate.detail.contains("covers localhost"), certificate.detail)
        let dns = try check(checks, " DNS")
        XCTAssertEqual(dns.status, .failed, "loopback is not a public address")
        XCTAssertEqual(try check(checks, " reachability").status, .warned)
    }

    func testAGoodSetupPassesWhereItCanBeProvenHere() throws {
        try OwnerKey.store(OwnerKey.generate(), in: directory)
        let checks = DoctorServeCheck.checks(options: try options(), oauthDirectory: directory, now: Date(),
                                             probe: probe(addresses: ["160.79.104.10"], answers: true))
        XCTAssertEqual(try check(checks, " owner key").status, .passed)
        XCTAssertEqual(try check(checks, " DNS").status, .passed)
        let reach = try check(checks, " reachability")
        XCTAssertEqual(reach.status, .passed)
        XCTAssertTrue(reach.detail.contains("proves nothing about reachability from Anthropic"), reach.detail)
    }

    func testAPortInTheURLWarnsThatClaudeNeeds443() throws {
        let checks = DoctorServeCheck.checks(options: try options("https://localhost:8443"), oauthDirectory: directory,
                                             now: Date(), probe: probe(addresses: [], answers: false))
        XCTAssertEqual(try check(checks, " URL").status, .warned)
        XCTAssertEqual(try check(checks, " DNS").status, .failed)
    }

    func testIPv6OnlyFails() throws {
        let dns = DoctorServeCheck.dnsCheck("phone.example.com", probe: probe(addresses: ["2606:4700::1"], answers: true))
        XCTAssertEqual(dns.status, .failed)
        XCTAssertTrue(dns.detail.contains("no A record"), dns.detail)
    }

    func testACertificateForAnotherHostFails() throws {
        let certificate = DoctorServeCheck.certificateCheck(try options("https://phone.example.com"), now: Date())
        XCTAssertEqual(certificate.status, .failed)
        XCTAssertTrue(certificate.detail.contains("phone.example.com"), certificate.detail)
    }

    func testTheInstalledAgentsPublicModeIsRead() throws {
        let plist = directory + "/agent.plist"
        let publicMode = try options("https://phone.example.com")
        let job = InstallAgentCommand.plist(executable: "/x/mirroir-mcp", port: 8765, logPath: "/x/log",
                                            publicMode: publicMode)
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: plist))
        XCTAssertEqual(try DoctorServeCheck.configuredOptions(plistPath: plist), publicMode)
        XCTAssertNil(try DoctorServeCheck.configuredOptions(plistPath: directory + "/none.plist"))
    }
}
