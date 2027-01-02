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
import os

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
        "/oauth.js": ViewerAsset(contentType: javascript, bytes: PackageResources.oauth_js),
        "/access.js": ViewerAsset(contentType: javascript, bytes: PackageResources.access_js),
        "/mirroir-logo.svg": ViewerAsset(contentType: svg, bytes: PackageResources.mirroir_logo_svg),
    ]

    /// The same files under `prefix`, the page at `prefix/`: how the public
    /// listener serves them beside `/mcp`. The page names its files by
    /// relative URLs, so it works at either root.
    static func files(under prefix: String) -> [String: ViewerAsset] {
        Dictionary(uniqueKeysWithValues: files.map { (prefix + $0.key, $0.value) })
    }
}

/// The window of the target a client last switched to, so the one frame
/// stream follows `switch_target`: a new window ID makes it reopen.
struct ActiveTargetWindowBridge: WindowBridging {
    let registry: TargetRegistry
    /// The target each window was last read from, by window ID.
    private let targets = OSAllocatedUnfairLock(initialState: [CGWindowID: String]())

    init(registry: TargetRegistry) { self.registry = registry }

    /// The shown target's own bridge, with the capabilities this wrapper
    /// does not forward (resuming a paused session, among them).
    var current: any WindowBridging { registry.shownTarget.bridge }
    private var bridge: any WindowBridging { current }

    /// The shown target's registry name, which a tool's `target`
    /// argument takes.
    var targetName: String { registry.shownTarget.name }
    func findProcess() -> NSRunningApplication? { bridge.findProcess() }
    func getWindowInfo() -> WindowInfo? {
        let target = registry.shownTarget
        let info = target.bridge.getWindowInfo()
        if let info { targets.withLock { $0[info.windowID] = target.name } }
        return info
    }

    /// Whether the running call may see pictures of `window`. One that no target was read from is refused to
    /// a caller who may only see the iPhone.
    func maySee(_ window: CGWindowID) -> Bool {
        guard let target = targets.withLock({ $0[window] }).flatMap(registry.resolve) else {
            return TargetRegistry.otherTargetRefusal("window \(window)") == nil
        }
        return registry.refusal(ofUsing: target) == nil
    }

    func getState() -> WindowState { bridge.getState() }
    func getOrientation() -> DeviceOrientation? { bridge.getOrientation() }
    func activate() { bridge.activate() }
    func isFrontmost() -> Bool { bridge.isFrontmost() }
}

/// The running viewer: one hub, its page and WebSocket listener, and the
/// native VNC listener.
final class ViewerService: @unchecked Sendable {
    let hub: ViewerHub
    let http: NetworkHTTPServer
    let vnc: RFBTCPListener

    private init(hub: ViewerHub, http: NetworkHTTPServer, vnc: RFBTCPListener) {
        self.hub = hub
        self.http = http
        self.vnc = vnc
    }

    private static func makeHub(caller: any ViewerToolCalling, bridge: ActiveTargetWindowBridge,
                                dragMode: ViewerDragMode) -> ViewerHub {
        ViewerHub(stream: WindowFrameStream(bridge: bridge), bridge: bridge, caller: caller, dragMode: dragMode,
                  maySeeWindow: { bridge.maySee($0) })
    }

    /// Where guests watch when this Mac runs no viewer: the same hub, reached by no viewer listener.
    static func guestHub(server: MCPServer, loop: SerialJobLoop, registry: TargetRegistry) -> ViewerHub {
        let bridge = ActiveTargetWindowBridge(registry: registry)
        return makeHub(caller: ViewerLoopToolCaller(server: server, loop: loop, bridge: bridge), bridge: bridge,
                       dragMode: configuredDragMode)
    }

    /// Start the viewer's listeners. Nothing captures until a client
    /// authenticates; the stream stops when the last one leaves.
    ///
    /// - Parameters:
    ///   - access: The browsers let in.
    ///   - password: The VNC password the native port requires.
    ///   - onFailure: Called when a listener that had started stops serving.
    /// - Throws: `HTTPServerError` when a port cannot be bound.
    static func start(options: ViewerOptions, access: ViewerAccess, password: String, allowedOrigins: Set<String>,
                      caller: any ViewerToolCalling, bridge: ActiveTargetWindowBridge, dragMode: ViewerDragMode,
                      onFailure: @escaping @Sendable (String) -> Void) throws -> ViewerService {
        let hub = makeHub(caller: caller, bridge: bridge, dragMode: dragMode)
        let http = try startHTTP(port: options.viewerPort, access: access, allowedOrigins: allowedOrigins, hub: hub,
                                 assets: ViewerAssets.files, onFailure: onFailure)
        let vnc = RFBTCPListener(port: options.vncPort, password: password, hub: hub, onFailure: onFailure)
        do {
            try vnc.start()
        } catch {
            http.stop()
            throw error
        }
        return ViewerService(hub: hub, http: http, vnc: vnc)
    }

    /// Bind and start the viewer's page and WebSocket port on 127.0.0.1.
    ///
    /// - Parameters:
    ///   - port: Port 0 lets the system choose; the Host rule then names the
    ///     port actually bound.
    ///   - access: The browsers let in, and the way for one to ask.
    ///   - allowedOrigins: Origins accepted besides the page's own.
    ///   - assets: The page's files by path; any other path is 404.
    ///   - readTimeout: How long a connection may take to send its request.
    /// - Throws: `HTTPServerError` when the port cannot be bound.
    static func startHTTP(port requestedPort: UInt16, access: ViewerAccess, allowedOrigins: Set<String>, hub: ViewerHub,
                          assets: [String: ViewerAsset], readTimeout: TimeInterval = NetworkHTTPServer.readTimeout,
                          onFailure: @escaping @Sendable (String) -> Void) throws -> NetworkHTTPServer {
        // The responder runs on the server's own queue, where asking the
        // server for its port would wait on itself: it reads this box instead.
        let boundPort = OSAllocatedUnfairLock(initialState: requestedPort)
        let server = NetworkHTTPServer(mode: .loopback(port: requestedPort), readTimeout: readTimeout,
                                       onFailure: onFailure)
        try server.start(responder: ViewerHTTPRoutes.loopbackResponder(
            endpoint: {
                ViewerEndpointConfig(port: boundPort.withLock { $0 }, gate: AccessGate(credential: .viewer(access)),
                                     allowedOrigins: allowedOrigins)
            },
            access: access, hub: hub, assets: assets))
        boundPort.withLock { $0 = server.boundPort ?? requestedPort }
        return server
    }

    /// The drag mode the settings ask for.
    static var configuredDragMode: ViewerDragMode {
        ViewerDragMode(rawValue: EnvConfig.viewerDragMode) ?? .handback
    }
}
