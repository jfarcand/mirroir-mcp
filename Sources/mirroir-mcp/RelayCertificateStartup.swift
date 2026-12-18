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
// ABOUTME: The start order of `serve --relay` with ACME: the tunnel first, then the certificate, then the public listener,
// ABOUTME: which binds once a servable certificate is on disk; renewals after that reach it through its file watcher.

import Foundation
import os

/// Wires the certificate manager between the tunnel and the public listener.
enum RelayCertificateStartup {

    /// The manager for `hostname`, writing the public listener's certificate files, whose
    /// challenge responder publishes its port in `routes`.
    ///
    /// - Throws: the CA file's error, `ACMEError.storage` for the account key, or
    ///   `SecureEnclaveKey.KeyError.unavailableForCertificates` on a Mac without a Secure Enclave.
    static func manager(hostname: String, options: ACMECertificateManager.Options, publicOptions: PublicServe.Options,
                        routes: RelayStreamRoutes) throws -> ACMECertificateManager {
        let responder = ACMEChallengeResponder(onPort: { routes.setChallenge($0) })
        return try ACMECertificateManager(
            hostname: hostname, options: options, certificatePath: publicOptions.certificatePath,
            keyPath: publicOptions.keyPath, transport: try ACMEURLSessionTransport(trustedCAFile: options.caFile),
            responder: responder)
    }

    /// Whether `error`, from `PublicServe.prepare`, is about the certificate files: the case
    /// in which an ACME-managed serve starts without its public listener and obtains one.
    static func isCertificateError(_ error: Error) -> Bool {
        error is TLSIdentityLoader.LoadError || error is PrivateFile.LoadError || error is TLSListener.ServeError
    }

    /// The certificate manager and the public listener it waits for, held until the process exits.
    private static let held = OSAllocatedUnfairLock<[any Sendable]>(initialState: [])

    /// Start `manager`. Each time it leaves a servable certificate on disk, the public listener
    /// is started unless it already runs, and its port is given to the tunnel's routes.
    ///
    /// - Parameters:
    ///   - running: The public listener when it is already serving.
    ///   - startPublic: Prepares and starts the public listener from the certificate files.
    ///   - onFailure: Called when the public listener cannot start once the certificate is there.
    static func run(_ manager: ACMECertificateManager, running: PublicServe?, routes: RelayStreamRoutes,
                    startPublic: @escaping @Sendable () throws -> PublicServe,
                    onFailure: @escaping @Sendable (String) -> Void) {
        let listener = LatePublicListener(running: running, start: startPublic)
        held.withLock { $0 += [manager as any Sendable, listener] }
        manager.start {
            do {
                if let port = try listener.startIfNeeded() { routes.setPublicListener(port) }
            } catch {
                onFailure("public mode could not start with the certificate obtained: \(error.localizedDescription)")
            }
        }
    }
}

/// The public listener of an ACME-managed serve, started at most once.
final class LatePublicListener: @unchecked Sendable {
    // @unchecked Sendable: `serving` is guarded by `lock`.

    private let lock = NSLock()
    private var serving: PublicServe?
    private let start: @Sendable () throws -> PublicServe

    init(running: PublicServe?, start: @escaping @Sendable () throws -> PublicServe) {
        serving = running
        self.start = start
    }

    /// Start the listener unless it serves already.
    ///
    /// - Returns: The port it was just bound to, or nil when it was already serving.
    /// - Throws: what preparing or starting it throws.
    func startIfNeeded() throws -> UInt16? {
        try lock.withLock {
            guard serving == nil else { return nil }
            let started = try start()
            serving = started
            DebugLog.persist("serve", "public listener started with the certificate obtained by ACME")
            return started.boundPort
        }
    }
}
