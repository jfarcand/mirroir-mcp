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
// ABOUTME: Tests the rules of sharing that need no state: ends, links, names, codes, marks and a guest's grant id.
// ABOUTME: Boundaries are tested at the exact second, where a guest would otherwise get one check too many.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class ShareRulesTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func share(endsIn seconds: TimeInterval = 3_600, link: ShareLink.State = .unused,
                       linkEndsIn linkSeconds: TimeInterval = 60, admission: UUID? = nil) -> Share {
        Share(id: ShareID(), name: "Robin", createdAt: now, endsAt: now + seconds,
              links: [ShareLink(hash: "h", madeAt: now, expiresAt: now + linkSeconds, state: link)],
              admission: admission.map {
                  ShareAdmission(id: $0, browserHash: "b", label: "Safari on Mac", admittedAt: now)
              })
    }

    func testAShareIsOverAtItsEnd() {
        XCTAssertTrue(ShareRules.isLive(share(endsIn: 1), at: now))
        XCTAssertFalse(ShareRules.isLive(share(endsIn: 0), at: now))
    }

    func testOnlyAnUnusedLinkInTimeLetsSomeoneIn() {
        XCTAssertTrue(ShareRules.canAdmit(link: "h", of: share(), at: now))
        XCTAssertFalse(ShareRules.canAdmit(link: "other", of: share(), at: now))
        XCTAssertFalse(ShareRules.canAdmit(link: "h", of: share(link: .spent), at: now))
        XCTAssertFalse(ShareRules.canAdmit(link: "h", of: share(link: .cancelled), at: now))
        XCTAssertFalse(ShareRules.canAdmit(link: "h", of: share(linkEndsIn: 0), at: now))
        XCTAssertFalse(ShareRules.canAdmit(link: "h", of: share(endsIn: 0), at: now))
    }

    func testOnlyTheBrowserLetInMayWatch() {
        let admission = UUID()
        XCTAssertTrue(ShareRules.mayWatch(share(admission: admission), admission: admission, at: now))
        XCTAssertFalse(ShareRules.mayWatch(share(admission: admission), admission: UUID(), at: now))
        XCTAssertFalse(ShareRules.mayWatch(share(), admission: admission, at: now))
        XCTAssertFalse(ShareRules.mayWatch(share(endsIn: 0, admission: admission), admission: admission, at: now))
    }

    func testNames() throws {
        XCTAssertEqual(try ShareRules.validName("  Priya \n"), "Priya")
        XCTAssertEqual(try ShareRules.validName("Zoë Ångström"), "Zoë Ångström")
        XCTAssertThrowsError(try ShareRules.validName("  ")) { XCTAssertEqual($0 as? ShareRules.Refusal, .nameEmpty) }
        XCTAssertThrowsError(try ShareRules.validName(String(repeating: "a", count: 41))) {
            XCTAssertEqual($0 as? ShareRules.Refusal, .nameTooLong)
        }
        for hostile in ["a\u{1B}[31mb", "a\u{202E}b", "a\nb"] {
            XCTAssertThrowsError(try ShareRules.validName(hostile)) {
                XCTAssertEqual($0 as? ShareRules.Refusal, .nameNotPlain)
            }
        }
        XCTAssertTrue(ShareRules.sameName("Zoë", "zoe"))
        XCTAssertFalse(ShareRules.sameName("Robin", "Robyn"))
    }

    func testHowLongAShareAndItsLinkLast() throws {
        let longest = TimingConstants.sharingMaxLifetimeSeconds
        XCTAssertEqual(try ShareRules.end(after: longest, from: now), now + TimeInterval(longest))
        for seconds in [0, -1, longest + 1] {
            XCTAssertThrowsError(try ShareRules.end(after: seconds, from: now))
        }
        XCTAssertEqual(ShareRules.linkEnd(from: now, shareEnd: now + 60), now + 60)
        XCTAssertEqual(ShareRules.linkEnd(from: now, shareEnd: now + TimeInterval(longest)),
                       now + TimeInterval(TimingConstants.sharingLinkLifetimeSeconds))
    }

    func testCodesAreSixDigitsAndNeverLookLikeAnAppsCode() {
        var bytes: [UInt8] = [255, 250, 4, 8, 2, 7, 1, 9]
        let code = GuestCode.draw { bytes.removeFirst() }
        XCTAssertEqual(code, "482719", "bytes past the last whole multiple of ten are thrown away")
        XCTAssertEqual(GuestCode.display(code), "482 719")
        XCTAssertEqual(GuestCode.normalized(" 482-719 "), code)
        for wrong in ["48271", "4827190", "48271a", "٤٨٢٧١٩", ""] { XCTAssertNil(GuestCode.normalized(wrong)) }
        XCTAssertNil(ApprovalCode.normalized(code, length: code.count))
        XCTAssertNil(GuestCode.normalized(ApprovalCode.draw(length: 6) { 0 }))
    }

    func testAMarkIsALetterAndADigit() {
        for _ in 0..<50 {
            let mark = Array(GuestCode.mark { UInt8.random(in: 0...255) })
            XCTAssertEqual(mark.count, 2)
            XCTAssertTrue(ApprovalCode.alphabet.contains(mark[0]) && GuestCode.markDigits.contains(mark[1]))
        }
    }

    func testAGuestGrantIDReadsBackExactlyOrNotAtAll() {
        let guest = GuestIdentity(share: ShareID(), admission: UUID())
        let id = GuestGrantID.make(for: guest)
        XCTAssertEqual(GuestGrantID.guest(of: id), guest)
        XCTAssertNotEqual(GuestGrantID.make(for: guest), id, "two grants of one guest differ")
        for wrong in [OAuthGrantStore.newGrantID(), "client:abc", "", "guest", "guest:::", id + ":x", id.uppercased(),
                      " " + id, String(id.dropLast())] {
            XCTAssertNil(GuestGrantID.guest(of: wrong), wrong)
        }
    }
}
