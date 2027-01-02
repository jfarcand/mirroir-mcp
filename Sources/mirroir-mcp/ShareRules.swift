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
// ABOUTME: The decisions of sharing, without state: is a share live, can a link be used, may a browser still watch.
// ABOUTME: Also what a guest may be called and how long a share and its link may last.

import Foundation
import HelperLib

/// Pure rules every part of sharing asks. Times are passed in.
enum ShareRules {

    /// Why the owner's request was not done. Each text says what to do.
    enum Refusal: LocalizedError, Equatable {
        case nameEmpty
        case nameTooLong
        case nameNotPlain
        case nameInUse(String)
        case durationOutOfRange
        case notLater
        case tooManyShares
        case noSuchShare
        case linkNotUsable

        var errorDescription: String? {
            switch self {
            case .nameEmpty: return "Give the person's name."
            case .nameTooLong:
                return "Use a name of \(TimingConstants.sharingMaxNameCharacters) characters at most."
            case .nameNotPlain: return "Use a name without line breaks or hidden characters."
            case .nameInUse(let name): return "The iPhone is already shared with \(name). Use another name."
            case .durationOutOfRange:
                return "A share can end at most "
                    + "\(TimingConstants.sharingMaxLifetimeSeconds / (24 * 3_600)) days from now."
            case .notLater: return "The share already lasts longer than that."
            case .tooManyShares:
                return "The iPhone is shared with \(TimingConstants.sharingMaxShares) people, the most there can be."
            case .noSuchShare: return "That share has ended."
            case .linkNotUsable: return "That link can no longer be used. Make a new one."
            }
        }
    }

    /// Whether `share` has not reached its end. The end itself is already past it.
    static func isLive(_ share: Share, at now: Date) -> Bool {
        share.endsAt > now
    }

    /// Whether the link `hash` of `share` can still let a browser in.
    static func canAdmit(link hash: String, of share: Share, at now: Date) -> Bool {
        guard isLive(share, at: now), let link = share.links.first(where: { $0.hash == hash }) else { return false }
        return link.state == .unused && link.expiresAt > now
    }

    /// Whether the browser let in as `admission` may watch `share` now.
    static func mayWatch(_ share: Share, admission: UUID, at now: Date) -> Bool {
        isLive(share, at: now) && share.admission?.id == admission
    }

    /// `name` as it is stored: trimmed, and refused when it holds anything a
    /// terminal or a page would have to hide.
    static func validName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Refusal.nameEmpty }
        guard trimmed.count <= TimingConstants.sharingMaxNameCharacters else { throw Refusal.nameTooLong }
        guard TerminalText.clean(trimmed, max: TimingConstants.sharingMaxNameCharacters) == trimmed else {
            throw Refusal.nameNotPlain
        }
        return trimmed
    }

    /// Whether two names are the same person to someone reading a list.
    static func sameName(_ one: String, _ other: String) -> Bool {
        one.compare(other, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }

    /// The end of a share that lasts `seconds` from `now`.
    static func end(after seconds: Int, from now: Date) throws -> Date {
        guard seconds > 0, seconds <= TimingConstants.sharingMaxLifetimeSeconds else {
            throw Refusal.durationOutOfRange
        }
        return now.addingTimeInterval(TimeInterval(seconds))
    }

    /// When a link made `now` for a share ending at `shareEnd` stops working.
    static func linkEnd(from now: Date, shareEnd: Date) -> Date {
        min(now.addingTimeInterval(TimeInterval(TimingConstants.sharingLinkLifetimeSeconds)), shareEnd)
    }
}
