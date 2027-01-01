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
// ABOUTME: The menu bar session's updates: looks for a newer release now and then, and installs it when asked.
// ABOUTME: The work runs off the main thread; AppUpdate checks the release and replaces the app.

import Foundation
import HelperLib

extension MenuBarSession {

    /// Seconds between two looks for a newer release. The registry itself is asked once a day.
    nonisolated static let updateInterval: TimeInterval = 3600

    /// Look for a newer release now and then, off the main thread.
    func readUpdates() {
        let find = system.newerVersion
        updateReads = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                let version = find()
                guard !Task.isCancelled else { return }
                if let version { await self?.found(version) }
                try? await Task.sleep(nanoseconds: UInt64(Self.updateInterval * 1_000_000_000))
            }
        }
    }

    /// A newer release stays known until this app is replaced: a later look that fails does not hide it.
    private func found(_ version: String) {
        if !facts.updating, facts.update != version { set { $0.update = version } }
    }

    /// Look for a newer release because the person asked, then call `answered`, which shows the answer.
    func checkForUpdates(answered: @escaping @MainActor () -> Void) {
        guard facts.askedCheck != .asking, !facts.updating else { return }
        set { $0.askedCheck = .asking }
        let check = system.checkForUpdate
        Task.detached { [weak self] in
            let answer = check()
            await self?.finishCheck(answer, answered: answered)
        }
    }

    private func finishCheck(_ answer: UpdateCheck.Answer, answered: @MainActor () -> Void) {
        if case .newer(let version) = answer { found(version) }
        set { $0.askedCheck = .answered(answer) }
        answered()
    }

    /// The menu closed: the answer it showed was read.
    func forgetUpdateAnswer() {
        if case .answered = facts.askedCheck { set { $0.askedCheck = nil } }
    }

    /// Install the newer release, then call `relaunch`. A failure is shown, and this app goes on.
    func installUpdate(_ version: String, relaunch: @escaping @MainActor () -> Void) {
        guard !isChangingAgent else { return }
        set {
            $0.failure = nil
            $0.updating = true
        }
        let install = system.installUpdate
        Task.detached { [weak self] in
            let result = Result { try install(version) }
            await self?.finishUpdate(result, relaunch: relaunch)
        }
    }

    private func finishUpdate(_ result: Result<String?, any Error>, relaunch: @MainActor () -> Void) {
        set { $0.updating = false }
        switch result {
        case .failure(let error):
            set { $0.failure = error.localizedDescription }
        case .success(let agentProblem):
            // The updated app finds the older agent and offers to update it.
            if let agentProblem { DebugLog.persist("menu", "the agent was not updated: \(agentProblem)") }
            relaunch()
        }
    }
}
