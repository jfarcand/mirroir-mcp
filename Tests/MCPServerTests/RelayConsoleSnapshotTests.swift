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
// ABOUTME: The relay terminal app's snapshot against crates/mirroir-relay-tui/src/state.rs, read from the repo itself.
// ABOUTME: Every object's keys and every enum's values must be the ones Rust declares: it refuses anything else.

import XCTest
@testable import mirroir_mcp

final class RelayConsoleSnapshotTests: XCTestCase {

    private static let stateRS = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("crates/mirroir-relay-tui/src/state.rs")

    /// The field names of `pub struct <name>` in state.rs.
    private func fields(of name: String) throws -> Set<String> {
        Set(try body(of: "pub struct \(name) {").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("pub "), let colon = trimmed.firstIndex(of: ":") else { return nil }
            return String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 4)..<colon])
        })
    }

    /// The variants of `pub enum <name>` in state.rs, in serde's snake_case.
    private func variants(of name: String) throws -> Set<String> {
        Set(try body(of: "pub enum \(name) {").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasSuffix(","), !trimmed.hasPrefix("//"), !trimmed.hasPrefix("#") else { return nil }
            return snakeCase(String(trimmed.dropLast()))
        })
    }

    private func body(of opening: String) throws -> [Substring] {
        let text = try String(contentsOf: Self.stateRS, encoding: .utf8)
        guard let start = text.range(of: opening) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "no \(opening) in state.rs"])
        }
        let rest = text[start.upperBound...]
        guard let end = rest.range(of: "\n}") else { throw CocoaError(.fileReadCorruptFile) }
        return rest[..<end.lowerBound].split(separator: "\n")
    }

    /// The fields of each variant of `GuestLine` in state.rs, by its kind.
    private func lineKinds() throws -> [String: Set<String>] {
        var (kinds, kind) = ([String: Set<String>](), "")
        for line in try body(of: "pub enum GuestLine {") where !line.contains("//") && !line.contains("#") {
            let word = String(line.trimmingCharacters(in: .whitespaces).prefix { $0.isLetter })
            if line.hasPrefix("        ") {
                kinds[kind]?.insert(word)
            } else if !word.isEmpty {
                kind = snakeCase(word)
                kinds[kind] = []
            }
        }
        return kinds
    }

    private func snakeCase(_ name: String) -> String {
        name.enumerated().map { index, character in
            character.isUppercase ? (index == 0 ? "" : "_") + character.lowercased() : String(character)
        }.joined()
    }

    /// A snapshot with every field and every optional field set.
    private func full() -> RelayConsoleSnapshot {
        let row = RelayConsoleSnapshot.Row(status: .ok, detail: "online", note: "relay.mirroir.dev")
        var snapshot = RelayConsoleSnapshot(screen: .panel, version: "0.56.0")
        snapshot.rail = RelayConsoleState.rail(current: .start)
        snapshot.checks = [.init(name: "Screen Recording", status: .fail, detail: "not allowed", fixHint: "turn it on",
                                 fixURL: PermissionGuidance.Pane.screenRecording.url)]
        snapshot.pair = .init(uri: "https://relay.mirroir.dev/pair", code: "WDJB-MJHT", expiresAt: 1_797_595_781,
                              fingerprint: "SHA256:abc", notice: "Next try in 20 s.",
                              approvedBy: "ada")
        snapshot.confirm = .init(account: "ada", provider: "GitHub", host: "relay.mirroir.dev", expiresAt: 1)
        snapshot.terms = .init(hostname: "h.relay.mirroir.dev", termsURL: "https://letsencrypt.org/terms.pdf")
        snapshot.start = .init(agent: row, tunnel: row, certificate: row)
        snapshot.mcpURL = "https://h.relay.mirroir.dev/mcp"
        snapshot.panel = .init(phone: row, relay: row, certificate: row, listening: .noServe, guests: row)
        snapshot.pending = [.init(client: "Claude", host: "claude.ai", ageS: 2, code: "K7QF-3WNA",
                                       address: "203.0.113.7")]
        snapshot.allowed = [.init(id: "g1", client: "Claude", host: "claude.ai", since: "Dec 3",
                             created: "Dec 3", renewed: "Dec 3", ends: "Dec 3")]
        snapshot.guests = .init(lines: [
            .heading("Guests"), .text("t"), .muted("m"), .notice(.wait, "n"), .note("n"), .step("1.", "R7"), .value("v"), .blank,
            .field("Now", "watching", .ok, selected: true),
            .init(kind: .row, status: .ok, selected: true, name: "Robin", state: "watching now", since: "since 13:50", until: "until 18:00"),
        ], keys: [.init("esc", "back")], link: "https://h.relay.mirroir.dev/share?t=x")
        snapshot.message = .init(kind: .error, text: "failed")
        return snapshot
    }

    private func object(_ snapshot: RelayConsoleSnapshot) throws -> [String: Any] {
        let data = Data(try snapshot.json().utf8)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func keys(_ value: Any?) throws -> Set<String> {
        let object = try XCTUnwrap(value as? [String: Any])
        return Set(object.keys)
    }

    private func first(_ value: Any?) -> Any? { (value as? [Any])?.first }

    func testEveryObjectHasTheKeysStateRSDeclares() throws {
        let top = try object(full())
        XCTAssertEqual(Set(top.keys), try fields(of: "State"))
        XCTAssertEqual(try keys(first(top["rail"])), try fields(of: "RailStep"))
        XCTAssertEqual(try keys(first(top["checks"])), try fields(of: "Check"))
        XCTAssertEqual(try keys(top["pair"]), try fields(of: "Pair"))
        XCTAssertEqual(try keys(top["confirm"]), try fields(of: "Confirm"))
        XCTAssertEqual(try keys(top["terms"]), try fields(of: "Terms"))
        XCTAssertEqual(try keys(top["start"]), try fields(of: "Start"))
        XCTAssertEqual(try keys((top["start"] as? [String: Any])?["agent"]), try fields(of: "Row"))
        XCTAssertEqual(try keys(top["panel"]), try fields(of: "Panel"))
        XCTAssertEqual(try keys(first(top["pending"])), try fields(of: "Pending"))
        XCTAssertEqual(try keys(first(top["allowed"])), try fields(of: "Allowed"))
        XCTAssertEqual(try keys(top["message"]), try fields(of: "Message"))
        let guests = try XCTUnwrap(top["guests"] as? [String: Any])
        XCTAssertEqual(Set(guests.keys), try fields(of: "Guests"))
        XCTAssertEqual(try keys(first(guests["keys"])), try fields(of: "GuestKey"))
    }

    func testEveryLineOfTheGuestsHasTheFieldsOfItsKind() throws {
        let guests = try XCTUnwrap(try object(full())["guests"] as? [String: Any])
        var sent: [String: Set<String>] = [:]
        for line in try XCTUnwrap(guests["lines"] as? [[String: Any]]) {
            sent[try XCTUnwrap(line["kind"] as? String)] = Set(line.keys).subtracting(["kind"])
        }
        XCTAssertEqual(sent, try lineKinds())
    }

    func testEveryEnumHasTheValuesStateRSDeclares() throws {
        typealias S = RelayConsoleSnapshot
        XCTAssertEqual(Set([S.Screen.checks, .pair, .confirm, .terms, .start, .connect, .panel, .guests].map(\.rawValue)),
                       try variants(of: "Screen"))
        XCTAssertEqual(Set([S.StepStatus.done, .current, .todo].map(\.rawValue)), try variants(of: "StepStatus"))
        XCTAssertEqual(Set([S.Status.ok, .fail, .wait, .info].map(\.rawValue)), try variants(of: "Status"))
        XCTAssertEqual(Set([S.Listening.on, .busy, .noServe].map(\.rawValue)), try variants(of: "Listening"))
        XCTAssertEqual(Set([S.MessageKind.error, .info].map(\.rawValue)), try variants(of: "MessageKind"))
    }

    func testOptionalFieldsThatAreNilAreLeftOut() throws {
        var snapshot = RelayConsoleSnapshot(screen: .checks)
        snapshot.checks = [.init(name: "macOS", status: .ok, detail: "27.2.1")]
        let top = try object(snapshot)
        XCTAssertEqual(Set(top.keys), ["screen", "rail", "checks", "pending", "allowed"])
        XCTAssertEqual(try keys(first(top["checks"])), ["name", "status", "detail"])
    }

    func testTimesAreWholeEpochSecondsAndNeverNegative() throws {
        XCTAssertEqual(RelayConsoleSnapshot.epochSeconds(Date(timeIntervalSince1970: 1_797_595_200.9)), 1_797_595_200)
        XCTAssertEqual(RelayConsoleSnapshot.epochSeconds(Date(timeIntervalSince1970: -5)), 0)
        let pair = try XCTUnwrap(try object(full())["pair"] as? [String: Any])
        XCTAssertEqual(pair["expires_at"] as? Int, 1_797_595_781)
    }

    func testTheJSONRoundTrips() throws {
        let snapshot = full()
        XCTAssertEqual(try JSONDecoder().decode(RelayConsoleSnapshot.self, from: Data(try snapshot.json().utf8)),
                       snapshot)
    }
}
