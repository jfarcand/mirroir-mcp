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
// ABOUTME: The guests screen in the snapshot: finished lines and keys, which the Rust display only lays out.
// ABOUTME: Each line is one flat object named by its kind, as `GuestLine` in state.rs reads it.

import Foundation

extension RelayConsoleSnapshot {

    struct GuestLine: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable {
            case heading, text, muted, notice, row, note, field, step, value, blank
        }

        let kind: Kind
        var text: String?
        var label: String?
        var value: String?
        var status: Status?
        var selected: Bool?
        var name: String?
        var state: String?
        var since: String?
        var until: String?

        static let blank = GuestLine(kind: .blank)
        /// A section's title.
        static func heading(_ text: String) -> Self { .init(kind: .heading, text: text) }
        static func text(_ text: String) -> Self { .init(kind: .text, text: text) }
        static func muted(_ text: String) -> Self { .init(kind: .muted, text: text) }
        /// Something to read first.
        static func notice(_ status: Status, _ text: String) -> Self { .init(kind: .notice, text: text, status: status) }
        /// A warning under the person above it.
        static func note(_ text: String) -> Self { .init(kind: .note, text: text) }
        static func field(_ label: String, _ value: String, _ status: Status? = nil, selected: Bool? = nil) -> Self {
            .init(kind: .field, label: label, value: value, status: status, selected: selected)
        }
        /// An instruction and the value to read out.
        static func step(_ text: String, _ value: String) -> Self { .init(kind: .step, text: text, value: value) }
        /// A value alone, never cut.
        static func value(_ text: String) -> Self { .init(kind: .value, text: text) }
    }

    struct GuestKey: Codable, Equatable, Sendable {
        let key: String
        let label: String
        let short: String

        init(_ key: String, _ label: String, short: String? = nil) {
            (self.key, self.label, self.short) = (key, label, short ?? label)
        }
    }

    struct Guests: Codable, Equatable, Sendable {
        var lines: [GuestLine]
        var keys: [GuestKey]
        /// The private link on show, which `c` copies.
        var link: String?
    }
}
