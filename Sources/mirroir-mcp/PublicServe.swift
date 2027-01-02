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
// ABOUTME: Starts serve's public mode: checks the certificate, builds the authorization server, its gates and its approval socket,
// ABOUTME: binds the one HTTPS listener on every interface, and swaps its certificate when the files are renewed.

import Foundation
import HelperLib

/// The public half of `serve`: one HTTPS listener whose every protected
/// route takes OAuth access tokens only. The loopback listeners run beside
/// it, unchanged, with the static token.
final class PublicServe: @unchecked Sendable {
    // @unchecked Sendable: every stored property is a `let` of a thread-safe type.

    /// The public part of a `serve` command line.
    struct Options: Equatable {
        let publicURL: PublicURL
        /// The port bound on every interface. 443 unless a router maps 443 to another port.
        let port: UInt16
        let certificatePath: String
        let keyPath: String
    }

    /// Why public mode refuses to start. Each description names the fix.
    enum SetupError: LocalizedError, Equatable {
        case gateUnavailable(String)

        var errorDescription: String? {
            switch self {
            case .gateUnavailable(let resource):
                return "No access gate can be built for \(resource)."
            }
        }
    }

    /// Everything checked before any listener binds.
    struct Prepared: @unchecked Sendable {
        // @unchecked Sendable: `TLSIdentity` wraps immutable Security objects.
        let options: Options
        let identity: TLSIdentity
        let authorization: LocalAuthorizationServer
        /// The approval socket, not bound yet. It alone holds the side of the
        /// desk that approves; the authorization server holds the other.
        let approvalSocket: ApprovalSocketServer
        /// Guards `/mcp`.
        let mcpGate: AccessGate
        /// Guards `/rfb`, when the viewer runs.
        let viewerGate: AccessGate?
        /// The guests the iPhone is shared with.
        let sharing: SharingEngine
        let ownerSignIn: OwnerSignIn
        /// Where the app and the commands reach sharing, not bound yet.
        let shareSocket: ShareSocketServer
    }

    /// The scope a token for `/mcp` carries.
    static let mcpScope = "mcp"
    /// The scope a token for the viewer's socket carries.
    static let viewerScope = "viewer"

    let authorization: LocalAuthorizationServer
    let listener: NetworkHTTPServer
    let watcher: TLSIdentityWatcher
    /// Where `mirroir-mcp auth approve` reaches this serve.
    let approvalSocket: ApprovalSocketServer
    /// Where the app and the `share` command reach this serve.
    let shareSocket: ShareSocketServer
    /// Each second: closes viewer sessions whose access token stopped admitting them, and ends shares whose time came.
    private let revocationWatch: DispatchSourceTimer?

    private init(authorization: LocalAuthorizationServer, listener: NetworkHTTPServer, watcher: TLSIdentityWatcher,
                 approvalSocket: ApprovalSocketServer, shareSocket: ShareSocketServer, revocationWatch: DispatchSourceTimer?) {
        self.authorization = authorization
        self.listener = listener
        self.watcher = watcher
        self.approvalSocket = approvalSocket
        self.shareSocket = shareSocket
        self.revocationWatch = revocationWatch
    }

    /// The resources public mode protects: `/mcp` first (the root metadata
    /// document describes the first), and the viewer's socket when it runs,
    /// reserved to the viewer page's own client.
    static func resources(for publicURL: PublicURL, viewer: Bool) -> [ProtectedResource] {
        var resources: [ProtectedResource] = []
        if let mcp = publicURL.resource(at: MCPHTTPEndpoint.path) {
            resources.append(ProtectedResource(identifier: mcp, scope: mcpScope))
        }
        if viewer, let socket = publicURL.resource(at: ViewerUpgradeCheck.socketPath) {
            resources.append(ProtectedResource(identifier: socket, scope: viewerScope,
                                               reservedFor: OAuthClient.viewerClientID))
        }
        return resources
    }

    /// The viewer page's address, where its client is sent back after the owner approves.
    /// What a connection to the public listener may hold before its request
    /// is whole: anyone can open one and send nothing, or send it slowly.
    static var connectionLimits: NetworkHTTPServer.ConnectionLimits {
        var limits = NetworkHTTPServer.ConnectionLimits(
            establish: TimeInterval(EnvConfig.servePublicHandshakeTimeoutSeconds),
            idle: TimeInterval(EnvConfig.servePublicIdleTimeoutSeconds),
            maxConnections: EnvConfig.servePublicMaxConnections,
            maxPerAddress: EnvConfig.servePublicMaxConnectionsPerAddress)
        limits.head = TimeInterval(EnvConfig.servePublicHeadTimeoutSeconds)
        limits.placeKept = TimeInterval(TimingConstants.servePublicPlaceKeptSeconds)
        limits.minimumBodyRate = EnvConfig.servePublicMinimumBodyBytesPerSecond
        return limits
    }

    static func viewerPageURL(for publicURL: PublicURL) -> String {
        publicURL.origin + PublicListenerRouter.viewerPrefix + "/"
    }

    /// Check what public mode needs, before anything binds: a certificate and
    /// key that load and name the host. The approval socket will live in
    /// `oauthDirectory`; the shares and their socket are in `sharingDirectory`.
    ///
    /// - Throws: `SetupError`, the certificate's load or serve errors, the
    ///   authorization server's setup errors, or the shares' read errors.
    static func prepare(_ options: Options, oauthDirectory: String, sharingDirectory: String,
                        viewer: Bool) throws -> Prepared {
        let identity = try TLSListener.loadServable(certificatePath: options.certificatePath,
                                                    keyPath: options.keyPath, host: options.publicURL.host)
        guard let issuer = options.publicURL.issuer else {
            throw LocalAuthorizationServer.SetupError.invalidIssuer(options.publicURL.origin)
        }
        let resources = resources(for: options.publicURL, viewer: viewer)
        let builtIn = viewer ? [OAuthClient.viewer(redirectURI: viewerPageURL(for: options.publicURL))] : []
        let desk = ApprovalDesk()
        let authorization = try LocalAuthorizationServer(issuer: issuer, resources: resources, directory: oauthDirectory,
                                                         approvals: desk.browser, builtInClients: builtIn)
        let approvalSocket = ApprovalSocketServer(path: ApprovalSocket.path(in: oauthDirectory), owner: desk.owner)
        guard let mcp = resources.first, let mcpGate = authorization.gate(for: mcp) else {
            throw SetupError.gateUnavailable(options.publicURL.origin + MCPHTTPEndpoint.path)
        }
        var viewerGate: AccessGate?
        if let socket = resources.first(where: { $0.scope == viewerScope }) {
            guard let gate = authorization.gate(for: socket) else {
                throw SetupError.gateUnavailable(socket.identifier.canonical)
            }
            viewerGate = gate
        }
        let sharing = try SharingEngine(directory: sharingDirectory, isServe: true)
        let ownerSignIn = OwnerSignIn(store: OwnerBrowserStore(directory: sharingDirectory),
                                      changed: { [weak sharing] in sharing?.changed() })
        let shareSocket = ShareSocketServer(directory: sharingDirectory, service: ShareOwnerService(
            engine: sharing, signIn: ownerSignIn, origin: options.publicURL.origin))
        return Prepared(options: options, identity: identity, authorization: authorization,
                        approvalSocket: approvalSocket, mcpGate: mcpGate, viewerGate: viewerGate,
                        sharing: sharing, ownerSignIn: ownerSignIn, shareSocket: shareSocket)
    }

    /// Bind the public listener, then the local sockets, and start watching the certificate.
    ///
    /// - Parameters:
    ///   - allowedOrigins: Browser origins `/mcp` accepts, as on loopback.
    ///   - mcpReply: Answers an MCP request that passed the checks of the endpoint it is given.
    ///   - viewerHub: The viewer's hub, when the viewer runs.
    ///   - guestHub: Where guests watch: the viewer's hub, or one of their own without it.
    ///   - relayURL: The relay this Mac is enrolled with, which the owner's page links to.
    ///   - relayed: Where a relay tunnel announces its loopback connections, when serve holds one:
    ///     the listener then reads the PROXY header of those, and names their client by it.
    ///   - connectPhone: Brings iPhone Mirroring back when the owner asks from the menu.
    ///   - onFailure: Called when the listener stops serving or cannot be bound again after a renewal.
    /// - Throws: `HTTPServerError` when the port cannot be bound, `ApprovalSocketError`
    ///   when a local socket cannot be.
    static func start(_ prepared: Prepared, allowedOrigins: Set<String>,
                      mcpReply: (MCPHTTPEndpoint.Config) -> @Sendable (HTTPRequest, any HTTPExchangeChannel) -> HTTPReply,
                      viewerHub: ViewerHub?, guestHub: ViewerHub?, relayURL: String? = nil, relayed: RelayedPeers? = nil,
                      connectPhone: (@Sendable () -> Bool)? = nil,
                      onFailure: @escaping @Sendable (String) -> Void) throws -> PublicServe {
        let options = prepared.options
        let mcp = MCPHTTPEndpoint.Config(gate: prepared.mcpGate, allowedOrigins: allowedOrigins)
        var viewer: PublicViewerRoutes?
        if let viewerHub, let gate = prepared.viewerGate {
            viewer = PublicViewerRoutes(hub: viewerHub, gate: gate)
        }
        if let guestHub { prepared.sharing.watch(guestHub) }
        let guests = GuestRoutes(publicURL: options.publicURL, engine: prepared.sharing,
                                 owner: prepared.ownerSignIn.browser, hub: guestHub, relayed: relayed)
        let owner = OwnerRoutes(
            publicURL: options.publicURL, engine: prepared.sharing, signIn: prepared.ownerSignIn.browser,
            mac: OwnerMac(name: Host.current().localizedName ?? "This Mac", relay: relayURL.map(OwnerMac.Relay.init(url:))),
            hasPicture: guestHub != nil)
        let routes = PublicRoutes(publicURL: options.publicURL, authorization: prepared.authorization, mcp: mcp,
                                  mcpReply: mcpReply(mcp), viewer: viewer, guests: guests, owner: owner)
        let listener = NetworkHTTPServer(
            mode: .publicTLS(port: options.port, identity: prepared.identity, relayed: relayed),
            limits: connectionLimits, onFailure: onFailure)
        try listener.start(responder: PublicListenerRouter.responder(routes))
        do {
            try prepared.approvalSocket.start(connectPhone: connectPhone)
            try prepared.shareSocket.start()
        } catch {
            prepared.approvalSocket.stop()
            listener.stop()
            throw error
        }
        let watcher = TLSIdentityWatcher(
            certificatePath: options.certificatePath, keyPath: options.keyPath, host: options.publicURL.host,
            onReload: { identity in
                do {
                    try listener.replaceIdentity(identity)
                } catch {
                    onFailure("the renewed certificate could not be served: \(error.localizedDescription)")
                }
            })
        watcher.start(serving: prepared.identity)
        let revocationWatch = watchGrants(prepared, viewer: viewer)
        return PublicServe(authorization: prepared.authorization, listener: listener, watcher: watcher,
                           approvalSocket: prepared.approvalSocket, shareSocket: prepared.shareSocket,
                           revocationWatch: revocationWatch)
    }

    /// Notice what the `auth` command and the menu bar app withdraw even when no request comes in, which
    /// forgets what that app may do, and close a viewer session once its access token stops admitting it: at
    /// once for a revocation this process makes, and within a reload
    /// interval for everything else (a revocation the `auth` command makes,
    /// the token's expiry, its client's removal), even when no request comes in.
    /// The same second ends the shares whose time came and cuts their guests.
    private static func watchGrants(_ prepared: Prepared, viewer: PublicViewerRoutes?) -> DispatchSourceTimer {
        let (authorization, sharing, ownerSignIn) = (prepared.authorization, prepared.sharing, prepared.ownerSignIn)
        let gate = viewer?.gate
        authorization.onRevoke { [weak hub = viewer?.hub] grantID in hub?.revoke(grantID: grantID) }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "mirroir.serve.revocations"))
        let interval = DispatchTimeInterval.seconds(TimingConstants.oauthStateReloadIntervalSeconds)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak authorization, weak sharing, weak ownerSignIn, weak hub = viewer?.hub] in
            sharing?.tick()
            ownerSignIn?.tick()
            authorization?.noticeExternalRevocations()
            if let gate { hub?.closeSessions(failing: gate) }
        }
        timer.resume()
        return timer
    }

    /// The port the public listener is bound to.
    var boundPort: UInt16? { listener.boundPort }

    func stop() {
        revocationWatch?.cancel()
        watcher.stop()
        approvalSocket.stop()
        shareSocket.stop()
        listener.stop()
    }
}
