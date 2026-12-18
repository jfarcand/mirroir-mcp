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
// ABOUTME: Settings for reaching serve's public mode through a relay: whether serve holds the tunnel, an extra CA file,
// ABOUTME: and a Cert Spotter API key for the certificate watch. The first two have a serve flag, which wins over the setting.

import Foundation

extension EnvConfig {

    // MARK: - Relay

    /// Whether `mirroir-mcp serve` holds a tunnel to the relay this Mac is
    /// enrolled with (same as `--relay`).
    public static var serveRelay: Bool {
        readBool("serveRelay", default: false)
    }

    /// A PEM file of CA certificates trusted for the relay's own certificate,
    /// instead of the system roots (`--relay-ca-file`). Empty trusts the system
    /// roots alone, or the file given at enrolment.
    public static var relayCAFile: String {
        (readString("relayCAFile", default: "") as NSString).expandingTildeInPath
    }

    /// The variable the Cert Spotter API key is read from when settings.json does not set it.
    public static let certSpotterAPIKeyVariable = "MIRROIR_CERT_SPOTTER_API_KEY"

    /// An SSLMate Cert Spotter API key the certificate watch sends as a bearer token, for a higher
    /// rate limit than the free one. Empty asks without one. Never logged or printed.
    public static var certSpotterAPIKey: String {
        readString("certSpotterAPIKey", envVar: certSpotterAPIKeyVariable, default: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
