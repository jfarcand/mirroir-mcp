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
// ABOUTME: Throwaway certificates for the TLS tests, made at test time by the system's /usr/bin/openssl in a temp dir.
// ABOUTME: A root, an intermediate and a localhost leaf, plus the malformed and mismatched keys the loader must refuse.

import Foundation
import Security
@testable import mirroir_mcp

/// A temporary directory of PEM files. Named-curve EC keys throughout:
/// LibreSSL's `req -newkey ec` writes explicit curve parameters, which the
/// Security framework cannot read, so keys come from `ecparam -name`. Every
/// signature names SHA-256: LibreSSL's `x509 -req` signs with SHA-1 unless
/// told otherwise, which macOS trust evaluation refuses.
final class TLSTestCertificates {

    static let openssl = "/usr/bin/openssl"
    static let validityDays = "2"

    /// When the leaf of a chain is valid.
    enum LeafValidity {
        /// From now, for `validityDays`.
        case current
        /// Over `expiredLeafDates`, long past.
        case expired
    }

    /// The validity of an expired leaf, in the form `openssl ca` reads.
    static let expiredLeafDates = (start: "20200101000000Z", end: "20200103000000Z")

    /// An openssl run that exited non-zero.
    struct OpenSSLFailure: Error, CustomStringConvertible {
        let arguments: [String]
        let status: Int32
        var description: String { "openssl \(arguments.joined(separator: " ")) exited \(status)" }
    }

    let directory: String

    init() throws {
        directory = NSTemporaryDirectory() + "tls-fixtures-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    func path(_ name: String) -> String { directory + "/" + name }

    func text(_ name: String) throws -> String { try String(contentsOfFile: path(name), encoding: .utf8) }

    func write(_ name: String, _ contents: String) throws {
        try Data(contents.utf8).write(to: URL(fileURLWithPath: path(name)))
    }

    /// Run openssl with `arguments` in the directory.
    func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.openssl)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw OpenSSLFailure(arguments: arguments, status: process.terminationStatus)
        }
    }

    /// A named-curve EC key in SEC1 PEM (`ecparam -name`), e.g. `prime256v1`, `secp384r1`.
    func ecKey(_ name: String, curve: String = "prime256v1") throws {
        try run(["ecparam", "-name", curve, "-genkey", "-noout", "-out", name])
    }

    /// `source` rewritten as PKCS#8 (`BEGIN PRIVATE KEY`) into `name`.
    func pkcs8(_ source: String, to name: String) throws {
        try run(["pkcs8", "-topk8", "-nocrypt", "-in", source, "-out", name])
    }

    /// Root and intermediate CAs, and a leaf for `subjectAltName` (by default
    /// `localhost` and 127.0.0.1) signed by the intermediate. Writes `root.pem`, `int.pem`, `leaf.pem`,
    /// `leaf.key` (PKCS#8), `leaf.sec1` (SEC1) and `fullchain.pem` (leaf then
    /// intermediate, as an ACME client writes it). The root and the intermediate are always valid.
    func makeChain(subjectAltName: String = "DNS:localhost,IP:127.0.0.1", leaf: LeafValidity = .current) throws {
        try ecKey("root.key")
        try run(["req", "-x509", "-new", "-sha256", "-key", "root.key", "-out", "root.pem", "-days", Self.validityDays,
                 "-subj", "/CN=mirroir test root",
                 "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign"])
        try ecKey("int.key")
        try run(["req", "-new", "-key", "int.key", "-out", "int.csr", "-subj", "/CN=mirroir test intermediate"])
        try write("int.ext", "basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n")
        try run(["x509", "-req", "-sha256", "-in", "int.csr", "-CA", "root.pem", "-CAkey", "root.key", "-set_serial", "2",
                 "-out", "int.pem", "-days", Self.validityDays, "-extfile", "int.ext"])
        try ecKey("leaf.sec1")
        try pkcs8("leaf.sec1", to: "leaf.key")
        try run(["req", "-new", "-key", "leaf.key", "-out", "leaf.csr", "-subj", "/CN=localhost"])
        try write("leaf.ext", "subjectAltName=\(subjectAltName)\nextendedKeyUsage=serverAuth\n"
                  + "keyUsage=critical,digitalSignature\n")
        switch leaf {
        case .current:
            try run(["x509", "-req", "-sha256", "-in", "leaf.csr", "-CA", "int.pem", "-CAkey", "int.key",
                     "-set_serial", "3", "-out", "leaf.pem", "-days", Self.validityDays, "-extfile", "leaf.ext"])
        case .expired:
            try signExpiredLeaf()
        }
        try write("fullchain.pem", try text("leaf.pem") + text("int.pem"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path("leaf.key"))
    }

    /// Sign `leaf.csr` into `leaf.pem` over `expiredLeafDates`. `x509 -req` refuses a validity
    /// that is over, so this is `openssl ca`, which takes both dates.
    private func signExpiredLeaf() throws {
        try write("ca.cnf", "[ca]\ndefault_ca=test\n[test]\nnew_certs_dir=.\ndatabase=index.txt\nserial=serial\n"
                  + "default_md=sha256\npolicy=any\nunique_subject=no\n[any]\ncommonName=supplied\n")
        try write("index.txt", "")
        try write("serial", "03\n")
        try run(["ca", "-batch", "-config", "ca.cnf", "-cert", "int.pem", "-keyfile", "int.key", "-in", "leaf.csr",
                 "-out", "leaf.pem", "-notext", "-startdate", Self.expiredLeafDates.start,
                 "-enddate", Self.expiredLeafDates.end, "-extfile", "leaf.ext"])
    }

    /// A self-signed `localhost` certificate for `keyName`, written to `name`.
    func selfSigned(_ name: String, key keyName: String) throws {
        try run(["req", "-x509", "-new", "-sha256", "-key", keyName, "-out", name, "-days", Self.validityDays,
                 "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
                 "-addext", "extendedKeyUsage=serverAuth"])
    }

    /// A certificate whose key names its curve by explicit parameters, as
    /// LibreSSL's `req -newkey ec` writes it, with that key in `name.key`.
    func explicitParameters(_ name: String) throws {
        try run(["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
                 "-keyout", name + ".key", "-out", name, "-days", Self.validityDays, "-subj", "/CN=localhost"])
    }

    /// A 2048-bit RSA key in PKCS#1 (`name`) and PKCS#8 (`name.pk8`).
    func rsaKey(_ name: String) throws {
        try run(["genrsa", "-out", name, "2048"])
        try pkcs8(name, to: name + ".pk8")
    }
}

/// A URLSession delegate that trusts only `anchor`, checking the host name
/// as a browser would, and hands every redirect back unfollowed so a test
/// can read `Location`, unless `followsRedirects`, as URLSession's default
/// does, for a test proving that the caller itself refuses them.
final class AnchoredSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let anchor: SecCertificate
    let followsRedirects: Bool
    init(anchor: SecCertificate, followsRedirects: Bool = false) {
        self.anchor = anchor
        self.followsRedirects = followsRedirects
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return completionHandler(.performDefaultHandling, nil)
        }
        SecTrustSetAnchorCertificates(trust, [anchor] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        guard SecTrustEvaluateWithError(trust, nil) else {
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        followsRedirects ? request : nil
    }
}
