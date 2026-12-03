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
// ABOUTME: The loopback bind of serve's listeners: 127.0.0.1 only, local peers only.
// ABOUTME: The loopback MCP endpoint, the viewer's page and WebSocket, and the native VNC port bind through it.

import Foundation
import Network

/// The parameters of a loopback listener. The address is fixed here, not a
/// parameter: a loopback port carries a token, a password or screen contents
/// in clear text, which is safe on loopback and nowhere else. Public mode
/// binds through `TLSListener` instead.
enum LoopbackListener {

    /// The only address a listener binds.
    static let host = "127.0.0.1"

    /// The address a listener is told to bind.
    static func localEndpoint(port: UInt16) -> NWEndpoint {
        .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
    }

    /// TCP parameters that bind loopback and accept local peers only.
    static func parameters(port: UInt16) -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = localEndpoint(port: port)
        parameters.acceptLocalOnly = true
        return parameters
    }
}
