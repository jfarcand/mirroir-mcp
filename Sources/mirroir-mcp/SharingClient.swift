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
// ABOUTME: Sharing as the terminal app and mirroir.app use it: one watch of the list, and the requests that change it.
// ABOUTME: What is changed here shows at once in the watch, also without serve, whose files are read only now and then.

import Foundation

struct SharingClient: Sendable {
    let directory: String
    /// Who is there. It is followed from `watch.start()` to `watch.stop()`.
    let watch: SharingFeed

    /// - Parameters:
    ///   - retryDelay: Seconds between two tries of the watch while serve does not answer.
    ///   - changed: Called on any thread after the watch learnt something.
    init(directory: String, retryDelay: TimeInterval, changed: (@Sendable () -> Void)? = nil) {
        self.directory = directory
        watch = SharingFeed(directory: directory, request: .watch, retryDelay: retryDelay, changed: changed)
    }

    /// Carry out `request`. Blocks for as long as serve takes, `sharingAnswerSeconds` at most.
    ///
    /// - Throws: when neither serve nor the files could be used.
    func perform(_ request: ShareRequest) throws -> ShareReply {
        try ShareOwnerControl(directory: directory).perform(request)
    }

    /// The list as it is after a change made here, which the watch uses until it learns more.
    func latest() -> SharingView? {
        guard case .view(let view) = try? perform(.list) else { return nil }
        watch.take(view)
        return view
    }

    /// Show the codes of `request`, an `admit` or `signIns`. They work until the feed is stopped.
    func codes(_ request: ShareRequest, changed: (@Sendable () -> Void)? = nil) -> SharingFeed {
        let feed = SharingFeed(directory: directory, request: request, changed: changed)
        feed.start()
        return feed
    }
}
