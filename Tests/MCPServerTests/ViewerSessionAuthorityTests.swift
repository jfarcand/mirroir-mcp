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
// ABOUTME: A live viewer session ends when the access token it was opened with stops admitting it: expiry, revocation,
// ABOUTME: its client's removal, a client-credentials token's revocation, or a revocation the other process wrote.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class ViewerSessionAuthorityTests: XCTestCase {

    private var fixture: OAuthTestServer!
    private var hub: ViewerHub!

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
        hub = ViewerFixtures.hub(stream: FedFrameStream(), caller: RecordingToolCaller())
    }

    override func tearDown() {
        hub = nil
        fixture = nil
    }

    /// The public client's access token for the socket, approved and exchanged.
    private func socketToken() throws -> String {
        let code = try fixture.code(["resource": OAuthTestServer.issuer + "/rfb", "scope": "viewer"])
        let exchanged = fixture.exchange(code)
        XCTAssertEqual(exchanged.status, 200)
        return try XCTUnwrap(OAuthTestServer.json(exchanged)["access_token"] as? String)
    }

    /// A session opened through the socket's gate with `token`, as the listener opens it.
    private func open(_ token: String, gate: AccessGate) throws -> InMemoryTransport {
        guard case .admitted(let grant?) = gate.admit(bearer: token) else {
            XCTFail("the token does not open the socket")
            return InMemoryTransport()
        }
        let transport = InMemoryTransport()
        let session = try RFBClientSession(hub: hub, transport: transport, auth: .preAuthenticatedToken,
                                           kind: "web", throttle: nil,
                                           principal: .application(
                                            ViewerSessionAuthority(grantID: grant.grantID, bearer: token)))
        session.start()
        XCTAssertTrue(transport.waitStarted())
        return transport
    }

    private func gate(_ resource: ProtectedResource) throws -> AccessGate {
        try XCTUnwrap(fixture.server.gate(for: resource))
    }

    func testASessionClosesOnceItsAccessTokenExpires() throws {
        let gate = try gate(fixture.rfb)
        let transport = try open(try socketToken(), gate: gate)
        fixture.clock.advance(TimeInterval(TimingConstants.oauthAccessTokenLifetimeSeconds) - 5)
        hub.closeSessions(failing: gate)
        XCTAssertFalse(waitUntil(timeout: 0.3) { transport.isClosed }, "a live token keeps its session")
        fixture.clock.advance(10)
        hub.closeSessions(failing: gate)
        XCTAssertTrue(waitUntil { transport.isClosed }, "the session ends with its token")
    }

    func testASessionClosesOnceItsClientIsRemoved() throws {
        let gate = try gate(fixture.rfb)
        let transport = try open(try socketToken(), gate: gate)
        XCTAssertTrue(try fixture.context.clients.remove(id: OAuthTestServer.publicClientID))
        hub.closeSessions(failing: gate)
        XCTAssertTrue(waitUntil { transport.isClosed }, "a removed client's sessions end")
    }

    func testAClientCredentialsSessionClosesOnceItsTokenIsRevoked() throws {
        let machine = try fixture.addMachineClient()
        let basic = ["authorization": OAuthTestServer.basic(machine.id, machine.secret)]
        let issued = fixture.post(OAuthMetadata.tokenPath, ["grant_type": "client_credentials"], headers: basic,
                                  origin: nil)
        XCTAssertEqual(issued.status, 200)
        let token = try XCTUnwrap(OAuthTestServer.json(issued)["access_token"] as? String)
        let gate = try gate(fixture.mcp)
        let transport = try open(token, gate: gate)
        XCTAssertEqual(fixture.post(OAuthMetadata.revokePath, ["token": token], headers: basic, origin: nil).status,
                       200)
        hub.closeSessions(failing: gate)
        XCTAssertTrue(waitUntil { transport.isClosed }, "a revoked client-credentials token ends its session")
    }

    /// Another target of this Mac than its iPhone is for an app that may do everything.
    func testALimitedViewerGetsNoFrameOfAWindowThatIsNotThePhones() throws {
        let stream = FedFrameStream()
        hub = ViewerHub(stream: stream, bridge: LockedWindowBridge(), caller: RecordingToolCaller(), dragMode: .handback,
                        pasteboard: MemoryPasteboard(), maySeeWindow: { _ in TargetRegistry.otherTargetRefusal("mac") == nil },
                        pollInterval: .milliseconds(50), makeEncoder: { _ in IdleVideoEncoder() })
        func asks(_ rules: CallerRules) throws -> InMemoryTransport {
            let transport = InMemoryTransport()
            let session = try RFBClientSession(
                hub: hub, transport: transport, auth: .preAuthenticatedToken, kind: "web", throttle: nil,
                principal: .application(ViewerSessionAuthority(grantID: "g", bearer: "t", rules: { rules })))
            session.start()
            XCTAssertTrue(transport.waitStarted())
            stream.publish(try ViewerFixtures.frame(sequence: 1))
            _ = try RFBTranscript(transport: transport).handshakeToken()
            transport.deliver(RFBClientMessage.setEncodings([RFBEncoding.raw]).serialized()
                              + RFBClientMessage.framebufferUpdateRequest(
                                incremental: false, rect: RFBRect(x: 0, y: 0, width: 64, height: 128)).serialized())
            stream.publish(try ViewerFixtures.frame(sequence: 2, shade: 0x90))
            return transport
        }
        let everything = try asks(.everything)
        XCTAssertTrue(waitUntil { !everything.unread.isEmpty })
        let limited = try asks(.chosen)
        XCTAssertFalse(waitUntil(timeout: 0.3) { !limited.unread.isEmpty }, "no pixel of that window")
        XCTAssertTrue(hub.shows(7, to: .owner), "the owner's own viewer")
    }

    func testOnlyTheSessionsTheGateRefusesAreClosed() throws {
        let gate = try gate(fixture.rfb)
        let kept = try open(try socketToken(), gate: gate)
        let other = try socketToken()
        let ended = try open(other, gate: gate)
        XCTAssertEqual(fixture.post(OAuthMetadata.revokePath, ["token": other,
                                                               "client_id": OAuthTestServer.publicClientID],
                                    origin: nil).status, 200)
        hub.closeSessions(failing: gate)
        XCTAssertTrue(waitUntil { ended.isClosed })
        XCTAssertFalse(kept.isClosed, "another grant's session stays open")
    }

    func testARevocationTheOtherProcessWroteIsReportedByTheNextChange() throws {
        let first = try socketToken()
        guard case .valid(let revoked) = fixture.server.verify(bearer: first, for: fixture.rfb.identifier) else {
            return XCTFail("no grant")
        }
        _ = try socketToken()
        let seen = SeenGrants()
        fixture.server.onRevoke { seen.add($0) }
        // Another process (`auth revoke`) withdraws the first grant; this
        // process then writes the file for another reason before its next look.
        let elsewhere = try OAuthGrantStore(directory: fixture.directory)
        XCTAssertEqual(try elsewhere.revoke(grantID: revoked.grantID), [revoked.grantID])
        _ = try socketToken()
        XCTAssertEqual(seen.ids, [revoked.grantID], "the change that re-read the file reports the revocation")
        XCTAssertEqual(fixture.server.verify(bearer: first, for: fixture.rfb.identifier), .invalid)
    }

    /// Grant ids the revoke hook was told about.
    private final class SeenGrants: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        func add(_ id: String) { lock.withLock { seen.append(id) } }
        var ids: [String] { lock.withLock { seen } }
    }
}
