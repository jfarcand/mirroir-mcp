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
// ABOUTME: The relay certificate check with an operator's CA file: the file alone is trusted, and only a file the user owns and nobody else can change.
// ABOUTME: A system root stands in for a publicly trusted certificate, so no network or fixture of a public site is needed.

import Foundation
import Security
import XCTest
@testable import mirroir_mcp

final class RelayServerTrustTests: XCTestCase {

    private var certificates: TLSTestCertificates?

    override func tearDown() {
        certificates?.remove()
        super.tearDown()
    }

    /// A test root made with openssl, in a directory of its own.
    private func testRoot() throws -> TLSTestCertificates {
        let made = try TLSTestCertificates()
        certificates = made
        try made.makeChain()
        return made
    }

    /// A trust of a certificate the system roots accept: one of those roots, checked on its own.
    private func systemTrustedTrust() throws -> SecTrust {
        var copied: CFArray?
        XCTAssertEqual(SecTrustCopyAnchorCertificates(&copied), errSecSuccess)
        let roots = try XCTUnwrap(copied as? [SecCertificate])
        for root in roots {
            var trust: SecTrust?
            guard SecTrustCreateWithCertificates(root, SecPolicyCreateBasicX509(), &trust) == errSecSuccess,
                  let trust else { continue }
            SecTrustSetNetworkFetchAllowed(trust, false)
            if RelayServerTrust.refusal(of: trust, extraAnchors: []) == nil {
                // A fresh trust: the evaluation above may have cached its result.
                var fresh: SecTrust?
                XCTAssertEqual(SecTrustCreateWithCertificates(root, SecPolicyCreateBasicX509(), &fresh), errSecSuccess)
                let unwrapped = try XCTUnwrap(fresh)
                SecTrustSetNetworkFetchAllowed(unwrapped, false)
                return unwrapped
            }
        }
        throw NoSystemRoot()
    }

    /// No root of the system passes on its own on this Mac.
    private struct NoSystemRoot: Error {}

    // MARK: - Pinning

    func testACAFileIsTheOnlyAnchorAndASystemTrustedCertificateIsRefused() throws {
        let anchors = try RelayServerTrust.anchors(trustedCAFile: try testRoot().path("root.pem"))
        XCTAssertEqual(anchors.count, 1)
        let trust = try systemTrustedTrust()
        XCTAssertNotNil(RelayServerTrust.refusal(of: trust, extraAnchors: anchors),
                        "with a CA file, a certificate the system roots accept is not trusted")
    }

    func testWithoutACAFileTheSystemRootsDecide() throws {
        XCTAssertNil(RelayServerTrust.refusal(of: try systemTrustedTrust(), extraAnchors: []))
    }

    // MARK: - The CA file itself

    func testACAFileReadableByAllIsLoaded() throws {
        let made = try testRoot()
        let path = made.path("root.pem")
        XCTAssertEqual(chmod(path, 0o644), 0)
        XCTAssertEqual(try RelayServerTrust.anchors(trustedCAFile: path).count, 1)
    }

    func testACAFileRootOwnsInADirectoryRootOwnsIsLoaded() throws {
        // The system's own bundle: owned by root, writable by nobody else, in root's directories.
        let path = "/private/etc/ssl/cert.pem"
        XCTAssertGreaterThan(try RelayServerTrust.anchors(trustedCAFile: path).count, 0)
    }

    func testACAFileOthersCanWriteIsRefused() throws {
        let made = try testRoot()
        let path = made.path("root.pem")
        XCTAssertEqual(chmod(path, 0o664), 0)
        XCTAssertThrowsError(try RelayServerTrust.anchors(trustedCAFile: path)) {
            XCTAssertEqual($0 as? RelayServerTrust.TrustError,
                           .unsafeFile(path, reason: PrivateFile.LoadError.permissionsTooOpen(path, mode: 0o664)))
        }
    }

    func testACAFileThatIsASymlinkIsRefused() throws {
        let made = try testRoot()
        let link = made.path("link.pem")
        XCTAssertEqual(symlink(made.path("root.pem"), link), 0)
        XCTAssertThrowsError(try RelayServerTrust.anchors(trustedCAFile: link)) {
            XCTAssertEqual($0 as? RelayServerTrust.TrustError,
                           .unsafeFile(link, reason: PrivateFile.LoadError.notRegularFile(link)))
        }
    }

    func testACAFileInADirectoryOthersCanChangeIsRefused() throws {
        let made = try testRoot()
        let path = made.path("root.pem")
        XCTAssertEqual(chmod(made.directory, 0o777), 0)
        defer { chmod(made.directory, 0o700) }
        XCTAssertThrowsError(try RelayServerTrust.anchors(trustedCAFile: path)) {
            XCTAssertEqual($0 as? RelayServerTrust.TrustError,
                           .unsafeFile(path, reason: PrivateFile.LoadError.directoryTooOpen(made.directory, mode: 0o777)))
        }
    }

    func testTheRefusalNamesTheFixForACAFile() {
        let path = "/somewhere/ca.pem"
        let message = RelayServerTrust.TrustError.unsafeFile(
            path, reason: .permissionsTooOpen(path, mode: 0o664)).errorDescription ?? ""
        XCTAssertTrue(message.contains("chmod 644 \(path)"), message)
        let owner = RelayServerTrust.TrustError.unsafeFile(path, reason: .wrongOwner(path)).errorDescription ?? ""
        XCTAssertTrue(owner.contains("owned by neither you nor root"), owner)
        XCTAssertFalse(message.contains("install-agent"), message)
    }
}
