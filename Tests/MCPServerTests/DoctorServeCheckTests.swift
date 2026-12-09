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
        // Short and private, as the approval socket in it needs.
        directory = try ApprovalSocketDirectory.make()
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
        let approval = try check(checks, " approval")
        XCTAssertEqual(approval.status, .warned, "no serve runs here")
        XCTAssertEqual(approval.detail, "no serve answers at \(directory)/approval.sock")
        XCTAssertEqual(approval.fixHint, "Start serve in public mode; `mirroir-mcp auth approve` needs it.")
        let certificate = try check(checks, " certificate")
        XCTAssertEqual(certificate.status, .warned, "a private CA is not trusted by this Mac: \(certificate.detail)")
        XCTAssertTrue(certificate.detail.contains("covers localhost"), certificate.detail)
        let dns = try check(checks, " DNS")
        XCTAssertEqual(dns.status, .failed, "loopback is not a public address")
        XCTAssertEqual(try check(checks, " reachability").status, .warned)
    }

    func testAGoodSetupPassesWhereItCanBeProvenHere() throws {
        let harness = ApprovalDeskHarness()
        let socket = ApprovalSocketServer(path: ApprovalSocket.path(in: directory), owner: harness.desk.owner)
        try socket.start()
        defer { socket.stop() }
        let waiter = try ApprovalSocketOwner(path: socket.path)
        defer { waiter.close() }
        let handle = try harness.open()
        let checks = DoctorServeCheck.checks(options: try options(), oauthDirectory: directory, now: Date(),
                                             probe: probe(addresses: ["160.79.104.10"], answers: true))
        let approval = try check(checks, " approval")
        XCTAssertEqual(approval.status, .passed)
        XCTAssertEqual(approval.detail, "serve answers at \(socket.path)")
        XCTAssertNotEqual(harness.desk.browser.outcome(handle: handle), .gone, "doctor's probe ends no one's wait")
        XCTAssertEqual(try check(checks, " DNS").status, .passed)
        let reach = try check(checks, " reachability")
        XCTAssertEqual(reach.status, .passed)
        XCTAssertTrue(reach.detail.contains("proves nothing about reachability from Anthropic"), reach.detail)
    }

    func testAnApprovalSocketThatCannotBeBoundFails() throws {
        let long = directory + "/" + String(repeating: "d", count: 80)
        let tooLong = DoctorServeCheck.approvalCheck(oauthDirectory: long)
        XCTAssertEqual(tooLong.status, .failed)
        XCTAssertTrue(tooLong.detail.contains("the system takes at most 103"), tooLong.detail)
        XCTAssertFalse(FileManager.default.fileExists(atPath: long), "doctor makes no directory")

        let open = directory + "/open"
        try FileManager.default.createDirectory(atPath: open, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let notPrivate = DoctorServeCheck.approvalCheck(oauthDirectory: open)
        XCTAssertEqual(notPrivate.status, .failed)
        XCTAssertEqual(notPrivate.detail, "\(open) must belong to you and have mode 0700.")

        let missing = DoctorServeCheck.approvalCheck(oauthDirectory: directory + "/none")
        XCTAssertEqual(missing.status, .warned, "a directory serve has not made yet is no failure")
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
