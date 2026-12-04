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
// ABOUTME: Tests that a forwarded call to a remote serve ends on cancel and at its deadline, however silent the remote.
// ABOUTME: A remote that accepted the request and never answers is a URL protocol that never replies.

import XCTest
import os
@testable import mirroir_mcp

final class RemoteTransportCancelTests: XCTestCase {

    /// A remote that takes the request and never answers. Test-only stand-in
    /// for a stuck serve: a real one would need a socket held open by hand.
    private final class SilentRemote: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {}
        override func stopLoading() {}
    }

    private func transport(isCancelled: @escaping @Sendable () -> Bool = { false }) -> URLSessionRemoteTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SilentRemote.self]
        return URLSessionRemoteTransport(session: URLSession(configuration: configuration), isCancelled: isCancelled)
    }

    private let request = RemoteRequest(url: URL(string: "http://127.0.0.1:1/mcp")!, body: Data("{}".utf8))

    func testACancelledCallStopsWaiting() {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { cancelled.withLock { $0 = true } }
        let started = Date()
        let outcome = transport(isCancelled: { cancelled.withLock { $0 } }).send(request, timeoutSeconds: 600)
        XCTAssertEqual(outcome, .failure(.call("the call to http://127.0.0.1:1/mcp was cancelled")))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testASilentRemoteEndsAtTheDeadline() {
        let started = Date()
        // URLSession's own timeout and the deadline end it at about the same moment;
        // either way the call fails instead of waiting on.
        guard case .failure = transport().send(request, timeoutSeconds: 1) else {
            return XCTFail("a remote that never answers is a failure")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }
}
