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
// ABOUTME: Split from TimingConstants.swift to stay under the 500-line limit.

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

    /// Connections the public listener serves at once
    /// (`servePublicMaxConnections`); the relay tunnel carries as many.
    public static let servePublicMaxConnections: Int = 64

    /// Connections one client address may hold on the public listener at once
    /// (`servePublicMaxConnectionsPerAddress`).
    public static let servePublicMaxConnectionsPerAddress: Int = 8

    /// Days before a certificate expires from which serve and doctor warn.
    public static let tlsExpiryWarningDays: Int = 14
}
