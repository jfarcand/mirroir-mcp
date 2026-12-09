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
// ABOUTME: Doctor's checks of serve's public mode: the URL, the approval socket, the certificate, DNS, a handshake from this Mac.
// ABOUTME: Read-only: it never creates a key, binds a port or changes a file; the network probes are injected for tests.

import Foundation
import HelperLib
import Security

/// Whether public mode is set up, as `mirroir-mcp doctor` shows it. Off is a
/// pass. On, each prerequisite is its own line, so a failure names its fix.
enum DoctorServeCheck {

    static let name = "Public mode"

    /// The network lookups the checks make, injected so tests stay offline.
    struct Probe: Sendable {
        /// Every address `host` resolves to, IPv4 and IPv6, as text.
        let resolve: @Sendable (String) -> [String]
        /// GET `url` over https; nil when it answered, else why not.
        let fetch: @Sendable (URL) -> String?

        static let live = Probe(resolve: resolveAddresses, fetch: fetchOnce)
    }

    /// Check the public mode the settings or the installed agent turn on.
    static func run() -> [DoctorCheck] {
        let options: PublicServe.Options?
        do {
            options = try configuredOptions(plistPath: InstallAgentPaths.live.plist)
        } catch {
            return [DoctorCheck(name: name, status: .failed, detail: error.localizedDescription,
                                fixHint: "Fix --public-url (or servePublicURL in settings.json).")]
        }
        return checks(options: options, oauthDirectory: OAuthStateFile.defaultDirectory, now: Date(), probe: .live)
    }

    /// Public mode as the installed agent runs it, else as the settings set it.
    ///
    /// - Throws: the `serve` argument errors of a public URL that does not parse.
    static func configuredOptions(plistPath: String) throws -> PublicServe.Options? {
        if let arguments = DoctorViewerCheck.agentArguments(plistPath: plistPath),
           let serve = arguments.firstIndex(of: ServeCommand.commandName),
           let publicMode = try ServeCommand.parseArguments(Array(arguments[(serve + 1)...])).publicMode {
            return publicMode
        }
        guard !EnvConfig.servePublicURL.isEmpty else { return nil }
        return try ServeCommand.parseArguments([]).publicMode
    }

    /// Every check of `options`; one passing line when public mode is off.
    static func checks(options: PublicServe.Options?, oauthDirectory: String, now: Date,
                       probe: Probe) -> [DoctorCheck] {
        guard let options else {
            return [DoctorCheck(name: name, status: .passed,
                                detail: "off (serve --public-url, or install-agent --public-url, turns it on)",
                                fixHint: nil)]
        }
        return [urlCheck(options), approvalCheck(oauthDirectory: oauthDirectory),
                certificateCheck(options, now: now), dnsCheck(options.publicURL.host, probe: probe),
                reachabilityCheck(options.publicURL, probe: probe)]
    }

    static func urlCheck(_ options: PublicServe.Options) -> DoctorCheck {
        let url = options.publicURL
        let detail = "\(url.origin)\(MCPHTTPEndpoint.path), listening on port \(options.port)"
        guard url.port == nil else {
            return DoctorCheck(name: name + " URL", status: .warned, detail: detail,
                               fixHint: "claude.ai connects on port 443 only: give a URL without a port, "
                                   + "and forward 443 to port \(options.port).")
        }
        return DoctorCheck(name: name + " URL", status: .passed, detail: detail, fixHint: nil)
    }

    /// Whether `mirroir-mcp auth approve` can reach a serve: the approval
    /// socket's path fits, its directory is private, and something answers.
    /// The probe connects and sends nothing, so a wait in progress goes on.
    static func approvalCheck(oauthDirectory: String) -> DoctorCheck {
        let check = name + " approval"
        let path = ApprovalSocket.path(in: oauthDirectory)
        do {
            _ = try ApprovalSocket.address(of: path)
            try ApprovalSocket.requirePrivate(oauthDirectory)
        } catch {
            return DoctorCheck(name: check, status: .failed, detail: error.localizedDescription,
                               fixHint: "The approval socket needs a short path in a directory only you can open.")
        }
        guard ApprovalSocket.answers(at: path) else {
            return DoctorCheck(name: check, status: .warned, detail: "no serve answers at \(path)",
                               fixHint: "Start serve in public mode; `mirroir-mcp auth approve` needs it.")
        }
        return DoctorCheck(name: check, status: .passed, detail: "serve answers at \(path)", fixHint: nil)
    }

    static func certificateCheck(_ options: PublicServe.Options, now: Date) -> DoctorCheck {
        let check = name + " certificate"
        let host = options.publicURL.host
        let identity: TLSIdentity
        do {
            identity = try TLSListener.loadServable(certificatePath: options.certificatePath,
                                                    keyPath: options.keyPath, host: host, now: now)
        } catch {
            return DoctorCheck(name: check, status: .failed, detail: error.localizedDescription,
                               fixHint: "Install an EC certificate for \(host) at \(options.certificatePath) "
                                   + "and its key at \(options.keyPath), readable by you alone.")
        }
        let expiry = TLSListener.notAfter(identity.leaf).map { " until \($0)" } ?? ""
        if let reason = untrustedReason(identity, host: host) {
            return DoctorCheck(name: check, status: .warned, detail: "covers \(host)\(expiry), but \(reason)",
                               fixHint: "claude.ai accepts only a publicly trusted certificate, such as one "
                                   + "from Let's Encrypt.")
        }
        if let days = TLSListener.daysLeftIfExpiringSoon(identity.leaf, now: now) {
            return DoctorCheck(name: check, status: .warned, detail: "expires in \(days) day(s)",
                               fixHint: "Renew it; serve loads the renewed files on its own.")
        }
        return DoctorCheck(name: check, status: .passed, detail: "covers \(host), trusted\(expiry)", fixHint: nil)
    }

    /// Why this Mac does not trust the chain for `host`, or nil when it does.
    static func untrustedReason(_ identity: TLSIdentity, host: String) -> String? {
        var trust: SecTrust?
        let chain = [identity.leaf] + identity.intermediates
        guard SecTrustCreateWithCertificates(chain as CFArray, SecPolicyCreateSSL(true, host as CFString),
                                             &trust) == errSecSuccess, let trust else {
            return "its chain could not be evaluated"
        }
        var error: CFError?
        guard SecTrustEvaluateWithError(trust, &error) else {
            return "this Mac does not trust its chain"
                + (error.map { " (\(CFErrorCopyDescription($0) as String))" } ?? "")
        }
        return nil
    }

    static func dnsCheck(_ host: String, probe: Probe) -> DoctorCheck {
        let check = name + " DNS"
        let addresses = probe.resolve(host)
        let ipv4 = addresses.filter { !$0.contains(":") }
        guard !ipv4.isEmpty else {
            return DoctorCheck(name: check, status: .failed,
                               detail: addresses.isEmpty ? "\(host) does not resolve" : "\(host) has no A record",
                               fixHint: "Give \(host) a public A record: claude.ai does not connect over IPv6 only.")
        }
        let local = ipv4.filter { AddressDenyList.isGlobal($0) != true }
        guard local.isEmpty else {
            return DoctorCheck(name: check, status: .failed,
                               detail: "\(host) resolves to \(local.joined(separator: ", ")), not a public address",
                               fixHint: "Point the A record at this network's public address.")
        }
        return DoctorCheck(name: check, status: .passed, detail: "\(host) -> \(ipv4.joined(separator: ", "))",
                           fixHint: nil)
    }

    static func reachabilityCheck(_ url: PublicURL, probe: Probe) -> DoctorCheck {
        let check = name + " reachability"
        let limit = "this proves nothing about reachability from Anthropic's addresses"
        guard let target = URL(string: url.origin + OAuthMetadata.protectedResourcePath) else {
            return DoctorCheck(name: check, status: .warned, detail: "no URL to try", fixHint: nil)
        }
        if let failure = probe.fetch(target) {
            return DoctorCheck(name: check, status: .warned,
                               detail: "\(url.origin) did not answer from this Mac (\(failure)); \(limit)",
                               fixHint: "Check that serve runs with --public-url and that port 443 is forwarded; "
                                   + "a router without hairpin NAT fails this check from inside.")
        }
        return DoctorCheck(name: check, status: .passed, detail: "\(url.origin) answered from this Mac; \(limit)",
                           fixHint: nil)
    }

    // MARK: - Live probes

    /// Seconds the live handshake probe waits.
    static let fetchTimeout: TimeInterval = 5

    static func resolveAddresses(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(list) }
        var addresses: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ai_next }) {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(entry.pointee.ai_addr, entry.pointee.ai_addrlen, &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if !addresses.contains(text) { addresses.append(text) }
        }
        return addresses
    }

    static func fetchOnce(_ url: URL) -> String? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = fetchTimeout
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let done = DispatchSemaphore(value: 0)
        let failure = FailureBox()
        session.dataTask(with: url) { _, response, error in
            if let error {
                failure.set(error.localizedDescription)
            } else if response == nil {
                failure.set("no response")
            }
            done.signal()
        }.resume()
        guard done.wait(timeout: .now() + fetchTimeout + 1) == .success else { return "timed out" }
        return failure.value
    }

    /// The one failure a probe's callback reports.
    private final class FailureBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: String?
        var value: String? { lock.withLock { stored } }
        func set(_ text: String) { lock.withLock { stored = text } }
    }
}
