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
// ABOUTME: The relay a connector dials: the host name its certificate must validate for, and the port.
// ABOUTME: Parsed from the URL given to `relay enroll`; the tunnel's WebSocket URL and the agent string derive from it.

import Foundation
import HelperLib

/// Where the tunnel is dialled: `https://<relay hostname>[:port]`.
struct RelayEndpoint: Equatable, Sendable {

    /// Why a relay URL is refused.
    enum ParseError: LocalizedError, Equatable {
        case notAHostname(String)

        var errorDescription: String? {
            switch self {
            case .notAHostname(let host):
                return "\(host) is not a DNS name a relay can have: lowercase letters, digits and hyphens, "
                    + "in labels of at most \(RelayTunnelLimits.maxLabel) characters."
            }
        }
    }

    /// The relay hostname, lower-case: the SNI, and the name the device signs.
    let host: String
    /// The port; 443 unless the URL names another.
    let port: Int

    /// - Throws: `PublicURL.ParseError` or `ParseError`.
    init(_ text: String) throws {
        let url = try PublicURL(text)
        guard RelayHostname.isValid(url.host) else { throw ParseError.notAHostname(url.host) }
        host = url.host
        port = url.port ?? ResourceIdentifier.defaultPort
    }

    /// The URL as `relay enroll` takes it and the enrolment file stores it.
    var url: String {
        port == ResourceIdentifier.defaultPort ? "https://\(host)" : "https://\(host):\(port)"
    }

    /// The WebSocket URL of the tunnel endpoint.
    var tunnelURL: URL? {
        URL(string: "wss://\(host):\(port)\(RelayTunnelLimits.path)")
    }

    /// The agent string of HELLO: software and system versions, printable
    /// ASCII, cut to the protocol's limit.
    static var agent: String {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let text = "mirroir-mcp/\(MirroirVersion.current) (macOS \(system.majorVersion).\(system.minorVersion))"
        let printable = text.utf8.filter { (0x20...0x7e).contains($0) }.prefix(RelayTunnelLimits.maxAgent)
        return String(decoding: printable, as: UTF8.self)
    }
}
