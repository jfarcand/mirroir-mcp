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
// ABOUTME: Settings of serve's public mode: the public URL that turns it on, the public port, the TLS files and the connection limits.
// ABOUTME: Each has a serve flag of the same meaning; the flag wins over the setting.

import Foundation

extension EnvConfig {

    // MARK: - Serve public mode

    /// The public URL of serve's HTTPS listener (`--public-url`), e.g.
    /// `https://phone.example.com`. Empty keeps serve on loopback only.
    public static var servePublicURL: String {
        readString("servePublicURL", default: "")
    }

    /// The port the public HTTPS listener binds (`--public-port`).
    public static var servePublicPort: Int {
        readInt("servePublicPort", default: TimingConstants.servePublicPort)
    }

    /// The certificate chain the public listener serves (`--tls-cert`).
    public static var serveTLSCertificate: String {
        expandingTilde(readString("serveTLSCertificate", default: defaultTLSPath(TimingConstants.serveTLSCertificateFileName)))
    }

    /// The private key of that certificate (`--tls-key`).
    public static var serveTLSKey: String {
        expandingTilde(readString("serveTLSKey", default: defaultTLSPath(TimingConstants.serveTLSKeyFileName)))
    }

    /// Seconds a connection to the public listener has to finish its TLS handshake.
    public static var servePublicHandshakeTimeoutSeconds: Int {
        readInt("servePublicHandshakeTimeoutSeconds", default: TimingConstants.servePublicHandshakeTimeoutSeconds)
    }

    /// Seconds a connection to the public listener may stay silent while its request is awaited.
    public static var servePublicIdleTimeoutSeconds: Int {
        readInt("servePublicIdleTimeoutSeconds", default: TimingConstants.servePublicIdleTimeoutSeconds)
    }

    /// Seconds a connection to the public listener has, once usable, to send its whole head.
    public static var servePublicHeadTimeoutSeconds: Int {
        readInt("servePublicHeadTimeoutSeconds", default: TimingConstants.servePublicHeadTimeoutSeconds)
    }

    /// Bytes per second a request body sent to the public listener must arrive at, at the least.
    public static var servePublicMinimumBodyBytesPerSecond: Int {
        readInt("servePublicMinimumBodyBytesPerSecond",
                default: TimingConstants.servePublicMinimumBodyBytesPerSecond)
    }

    /// Connections the public listener serves at once.
    public static var servePublicMaxConnections: Int {
        readInt("servePublicMaxConnections", default: TimingConstants.servePublicMaxConnections)
    }

    /// Connections one client address may hold on the public listener at once.
    public static var servePublicMaxConnectionsPerAddress: Int {
        readInt("servePublicMaxConnectionsPerAddress",
                default: TimingConstants.servePublicMaxConnectionsPerAddress)
    }

    /// `~/.mirroir-mcp/tls/<name>`.
    static func defaultTLSPath(_ name: String) -> String {
        PermissionPolicy.globalConfigDir + "/\(TimingConstants.serveTLSDirectoryName)/\(name)"
    }

    private static func expandingTilde(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }
}
