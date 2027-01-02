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
// ABOUTME: Defaults of serve's public mode: the public port, the TLS file locations, connection limits and the reload cadence.
// ABOUTME: The serve* and tls* settings read these through EnvConfig.

/// Public-mode defaults. Settings keys of the same name are read through `EnvConfig`.
extension TimingConstants {

    /// The port the public HTTPS listener binds (`servePublicPort`).
    public static let servePublicPort: Int = 443

    /// The directory, under the config directory, that holds the certificate copies.
    public static let serveTLSDirectoryName = "tls"

    /// File name of the certificate chain, as ACME clients write it.
    public static let serveTLSCertificateFileName = "fullchain.pem"

    /// File name of the private key, as ACME clients write it.
    public static let serveTLSKeyFileName = "privkey.pem"

    /// Seconds between two looks at the certificate and key files. Polling,
    /// because certbot swaps symlinks, which a file watch does not follow.
    public static let tlsReloadPollSeconds: Int = 60

    /// Seconds a connection to the public listener has to finish its TLS
    /// handshake (`servePublicHandshakeTimeoutSeconds`).
    public static let servePublicHandshakeTimeoutSeconds: Int = 10

    /// Seconds a connection to the public listener may stay silent while its
    /// request is awaited (`servePublicIdleTimeoutSeconds`).
    public static let servePublicIdleTimeoutSeconds: Int = 15

    /// Seconds a connection to the public listener has, once usable, to send
    /// its whole head, however its bytes trickle in (`servePublicHeadTimeoutSeconds`).
    public static let servePublicHeadTimeoutSeconds: Int = 10

    /// Bytes per second a request body sent to the public listener must
    /// arrive at, at the least (`servePublicMinimumBodyBytesPerSecond`).
    public static let servePublicMinimumBodyBytesPerSecond: Int = 4_096

    /// Seconds a connection to the public listener keeps its place, when every
    /// place is taken, without a whole request or an access token: more than a
    /// handshake and a head take on a slow mobile link.
    public static let servePublicPlaceKeptSeconds: Int = 3

    /// Seconds a request body is given beside its minimum rate: more than a
    /// lost packet's retransmission, so a small body is never cut short.
    public static let serveBodyGraceSeconds: Int = 5

    /// Connections the public listener serves at once
    /// (`servePublicMaxConnections`); the relay tunnel carries as many.
    public static let servePublicMaxConnections: Int = 64

    /// Connections one client address may hold on the public listener at once
    /// (`servePublicMaxConnectionsPerAddress`).
    public static let servePublicMaxConnectionsPerAddress: Int = 8

    /// Days before a certificate expires from which serve and doctor warn.
    public static let tlsExpiryWarningDays: Int = 14
}
