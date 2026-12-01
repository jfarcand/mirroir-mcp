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
// ABOUTME: Starts the live viewer inside `mirroir-mcp serve`: the frame stream, the hub, and its two loopback listeners.
// ABOUTME: The stream follows whichever target is active, so switch_target moves the viewer with the agent.

import AppKit
import CoreGraphics
import Foundation
import HelperLib

/// The viewer's part of a `serve` command line.
struct ViewerOptions: Equatable {
    /// Port of the page and its WebSocket.
    let viewerPort: UInt16
    /// Port of the native VNC listener.
    let vncPort: UInt16
    /// File holding the VNC password.
    let passwordFile: String
}

/// The files of the viewer's page, by request path, each embedded in the
/// binary with `.embedInCode` from `Sources/mirroir-mcp/Resources/viewer/`.
/// A path not listed is answered 404.
enum ViewerAssets {
    static let html = "text/html; charset=utf-8"
    static let css = "text/css; charset=utf-8"
    /// ES modules are refused under `nosniff` without a JavaScript type.
    static let javascript = "text/javascript; charset=utf-8"
    static let svg = "image/svg+xml"

    static let files: [String: ViewerAsset] = [
        "/": ViewerAsset(contentType: html, bytes: PackageResources.index_html),
        "/viewer.css": ViewerAsset(contentType: css, bytes: PackageResources.viewer_css),
        "/app.js": ViewerAsset(contentType: javascript, bytes: PackageResources.app_js),
        "/rfb-wire.js": ViewerAsset(contentType: javascript, bytes: PackageResources.rfb_wire_js),
        "/rfb-session.js": ViewerAsset(contentType: javascript, bytes: PackageResources.rfb_session_js),
        "/painter.js": ViewerAsset(contentType: javascript, bytes: PackageResources.painter_js),
        "/input.js": ViewerAsset(contentType: javascript, bytes: PackageResources.input_js),
        "/mirroir-logo.svg": ViewerAsset(contentType: svg, bytes: PackageResources.mirroir_logo_svg),
    ]
}

/// The window of whichever target is active right now, so the one frame
/// stream follows `switch_target`: a new window ID makes it reopen.
struct ActiveTargetWindowBridge: WindowBridging {
    let registry: TargetRegistry

    /// The active target's own bridge, with the capabilities this wrapper
    /// does not forward (resuming a paused session, among them).
    var current: any WindowBridging { registry.activeTarget.bridge }
    private var bridge: any WindowBridging { current }

    /// The active local target's registry name, which a tool's `target`
    /// argument takes.
    var targetName: String { registry.activeTargetName }
    func findProcess() -> NSRunningApplication? { bridge.findProcess() }
    func getWindowInfo() -> WindowInfo? { bridge.getWindowInfo() }
    func getState() -> WindowState { bridge.getState() }
    func getOrientation() -> DeviceOrientation? { bridge.getOrientation() }
    func activate() { bridge.activate() }
    func isFrontmost() -> Bool { bridge.isFrontmost() }
}

/// The running viewer: one hub, its page and WebSocket listener, and the
/// native VNC listener.
final class ViewerService: @unchecked Sendable {
    let hub: ViewerHub
    let http: ViewerHTTPListener
    let vnc: RFBTCPListener

    private init(hub: ViewerHub, http: ViewerHTTPListener, vnc: RFBTCPListener) {
        self.hub = hub
        self.http = http
        self.vnc = vnc
    }

    /// Start the viewer's listeners. Nothing captures until a client
    /// authenticates; the stream stops when the last one leaves.
    ///
    /// - Parameters:
    ///   - token: The serve token the WebSocket must present.
    ///   - password: The VNC password the native port requires.
    ///   - onFailure: Called when a listener that had started stops serving.
    /// - Throws: `HTTPServerError` when a port cannot be bound.
    static func start(options: ViewerOptions, token: String, password: String, allowedOrigins: Set<String>,
                      caller: any ViewerToolCalling, bridge: any WindowBridging, dragMode: ViewerDragMode,
                      onFailure: @escaping @Sendable (String) -> Void) throws -> ViewerService {
        let stream = WindowFrameStream(bridge: bridge)
        let hub = ViewerHub(stream: stream, bridge: bridge, caller: caller, dragMode: dragMode)
        let http = ViewerHTTPListener(
            config: ViewerEndpointConfig(port: options.viewerPort, token: token, allowedOrigins: allowedOrigins),
            hub: hub, assets: ViewerAssets.files, onFailure: onFailure)
        let vnc = RFBTCPListener(port: options.vncPort, password: password, hub: hub, onFailure: onFailure)
        try http.start()
        do {
            try vnc.start()
        } catch {
            http.stop()
            throw error
        }
        return ViewerService(hub: hub, http: http, vnc: vnc)
    }

    /// The drag mode the settings ask for.
    static var configuredDragMode: ViewerDragMode {
        ViewerDragMode(rawValue: EnvConfig.viewerDragMode) ?? .handback
    }
}
