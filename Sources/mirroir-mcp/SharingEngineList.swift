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
// ABOUTME: Draws the one list of shares from the live ones, the history and the guests who wait.
// ABOUTME: Shares whose end is on no disk are on it too, since a restart could bring them back.

import Foundation
import HelperLib

extension SharingEngine {

    /// What the owner is shown, everywhere.
    func list() -> SharingList {
        let current = now()
        let records = Dictionary(log.all().map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        // One that reached its end time cannot come back, whatever the file holds.
        let unsaved = registry.endsNotSaved().keys.compactMap { records[$0] }
            .filter { $0.ending != nil && $0.ending?.cause != .time }
        let shown = Set(unsaved.map(\.id))
        return SharingList(
            at: current,
            shares: registry.all().map { live($0, records[$0.id], at: current) }
                + unsaved.map { endNotSaved($0, at: current) },
            ended: records.values.filter { !shown.contains($0.id) }.compactMap { EndedShare($0, at: current) },
            isUnreadable: registry.isUnreadable)
    }

    private func live(_ share: Share, _ record: ShareRecord?, at current: Date) -> SharedWith {
        let record = record ?? ShareRecord(share)
        let link = share.links.last { ShareRules.canAdmit(link: $0.hash, of: share, at: current) }
        return SharedWith(
            id: share.id, name: share.name, createdAt: share.createdAt, endsAt: share.endsAt,
            // Without serve nobody can watch, whatever a serve that was killed left in the file.
            state: (log.isServe ? record.visits.connectedSince : nil).map { .watching(since: $0) }
                ?? .notWatching(lastSeen: record.visits.lastSeen),
            browser: share.admission?.label, admittedAt: share.admission?.admittedAt,
            link: link.map { .usable(until: $0.expiresAt) } ?? .none,
            waiting: desk.waiting(for: share.id), trouble: desk.trouble(of: share.id),
            figures: ShareFigures(record, at: current))
    }

    private func endNotSaved(_ record: ShareRecord, at current: Date) -> SharedWith {
        SharedWith(
            id: record.id, name: record.name, createdAt: record.createdAt, endsAt: record.endsAt,
            state: .endNotSaved(at: record.ending?.at ?? current), browser: record.browser,
            admittedAt: record.admittedAt, link: .none,
            waiting: nil, trouble: nil, figures: ShareFigures(record, at: current))
    }
}
