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
// ABOUTME: What each page of the owner shows in place: its rows keep their order, and a share ended there keeps its row.
// ABOUTME: In memory only, and lost with the process: a view never decides what an action may do.

import Foundation
import HelperLib

/// What one page shows from one load to the next, so that no row moves under the owner's pointer.
struct OwnerView: Equatable, Sendable {

    /// What an End made from this page did to one share.
    struct RowEnd: Equatable, Sendable {
        let wasWatching: Bool
        /// A browser had been let in.
        let hadBrowser: Bool
        /// It was over before.
        let wasOver: Bool
    }

    /// The last End made from this page.
    struct LastEnd: Equatable, Sendable {
        /// The share asked for; nil for every share.
        let asked: ShareID?
        let result: ShareEndResult
    }

    let id: String
    /// In the order they are shown.
    fileprivate(set) var rows: [ShareID]
    fileprivate(set) var ends: [ShareID: RowEnd] = [:]
    fileprivate(set) var last: LastEnd?
}

/// Session accumulator: the views of every signed-in browser, the last used last. All state is under `lock`.
final class OwnerViews: @unchecked Sendable {

    private struct Entry {
        let browser: UUID
        var view: OwnerView
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    /// The view `id` of `browser`, or a fresh one when it has no such view.
    /// Shares it has not shown yet go last.
    func view(_ id: String?, of browser: UUID, showing list: SharingList) -> OwnerView {
        lock.withLock { use(id, of: browser, showing: list) { _ in } }
    }

    /// Keep what an End made from the view `id` did. Returns the view that shows it.
    func noted(_ end: OwnerView.LastEnd, hadBrowser: Set<ShareID>, in id: String?, of browser: UUID,
               showing list: SharingList) -> OwnerView {
        lock.withLock {
            use(id, of: browser, showing: list) { view in
                let over = end.result.shares + end.result.others
                // A page that did not show them yet, as after serve started again, shows them first.
                view.rows = over.map(\.id).filter { !view.rows.contains($0) } + view.rows
                // A second press of the same button changes nothing, and must not replace what the first one did.
                let isRepeat = end.result.outcome == .alreadyEnded ? over.contains { view.ends[$0.id]?.wasOver == false }
                    : end.asked == nil && over.isEmpty && view.last.map { $0.asked == nil } == true
                guard !isRepeat else { return }
                for share in over {
                    // An end tried again, to save it: who was cut the first time was cut by this page.
                    let before = view.ends[share.id].flatMap { $0.wasOver ? nil : $0 }
                    view.ends[share.id] = OwnerView.RowEnd(
                        wasWatching: end.result.wereWatching.contains(share.id) || before?.wasWatching == true,
                        hadBrowser: hadBrowser.contains(share.id) || before?.hadBrowser == true,
                        wasOver: end.result.outcome == .alreadyEnded)
                }
                view.last = end
            }
        }
    }

    /// The browser signed out.
    func forget(_ browser: UUID) { lock.withLock { entries.removeAll { $0.browser == browser } } }

    /// Under `lock`.
    private func use(_ id: String?, of browser: UUID, showing list: SharingList,
                     _ change: (inout OwnerView) -> Void) -> OwnerView {
        let index = id.flatMap { id in entries.firstIndex { $0.browser == browser && $0.view.id == id } }
        var view = index.map { entries.remove(at: $0).view } ?? OwnerView(id: HostCookie.freshValue(), rows: [])
        view.rows += list.shares.map(\.id).filter { !view.rows.contains($0) }
        change(&view)
        let known = Set(list.shares.map(\.id)).union(list.ended.map(\.id))
        view.rows.removeAll { !known.contains($0) }
        view.ends = view.ends.filter { known.contains($0.key) }
        entries.append(Entry(browser: browser, view: view))
        if entries.count(where: { $0.browser == browser }) > TimingConstants.sharingViewsPerBrowser,
           let oldest = entries.firstIndex(where: { $0.browser == browser }) { entries.remove(at: oldest) }
        let most = TimingConstants.sharingViewsPerBrowser * TimingConstants.sharingMaxSignedInBrowsers
        entries.removeFirst(max(0, entries.count - most))
        return view
    }
}
