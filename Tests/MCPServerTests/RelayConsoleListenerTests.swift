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
// ABOUTME: Tests for RelayConsoleListener on its own: it starts at most once, refuses only on an open wait, and a
// ABOUTME: stop closes the connection, which is what ends the wait at serve.

import XCTest
@testable import mirroir_mcp

final class RelayConsoleListenerTests: XCTestCase {

    private func eventually(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertTrue(condition(), "not reached in 5 s", file: file, line: line)
    }

    func testRefuseNeedsAnOpenWaitAndStopClosesIt() {
        let channel = ScriptedApprovalChannel([.waiting(seconds: 600)])
        let opener = ScriptedApprovalOpener([channel])
        let clock = Date(timeIntervalSince1970: 1_000)
        let listener = RelayConsoleListener(opener: opener, retryDelay: 0.01, now: { clock })

        XCTAssertFalse(listener.refuse(code: "K7QF-3WNA"), "no wait before start")
        listener.start()
        listener.start()
        eventually { listener.current.listening == .on }
        XCTAssertEqual(listener.current.until, clock.addingTimeInterval(600))
        XCTAssertTrue(listener.refuse(code: "K7QF-3WNA"))
        XCTAssertEqual(channel.sent, [.wait, .refuse(code: "K7QF-3WNA")])

        listener.stop()
        eventually { !listener.refuse(code: "K7QF-3WNA") }
        XCTAssertEqual(opener.opens, 1, "one start, one connection")
    }

    func testNoServeIsShownAndTriedAgain() {
        let opener = ScriptedApprovalOpener([nil, nil, ScriptedApprovalChannel([.waiting(seconds: 60)])])
        let listener = RelayConsoleListener(opener: opener, retryDelay: 0.01, now: { Date() })
        XCTAssertEqual(listener.current.listening, .noServe)
        listener.start()
        eventually { listener.current.listening == .on }
        XCTAssertEqual(opener.opens, 3)
        listener.stop()
    }
}
