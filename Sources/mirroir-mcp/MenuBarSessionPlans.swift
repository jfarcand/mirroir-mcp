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
// ABOUTME: The menu bar session's plans: asks the relay what it offers, and keeps the paid plan chosen until pairing ends.
// ABOUTME: The relay is asked off the main thread, only when someone turns the relay on.

import Foundation
import HelperLib

/// A paid plan someone chose, and the plan this Mac has until it is paid.
struct RelayPlanChoice: Equatable, Sendable {
    let plan: RelayPlan
    let free: RelayPlan

    /// `plan` as a choice among `plans`; nil when it asks for no payment.
    init?(_ plan: RelayPlan, among plans: [RelayPlan]) {
        guard plan.month != nil, let free = plans.first else { return nil }
        self.plan = plan
        self.free = free
    }
}

extension MenuBarSession {

    /// Where a plan is chosen and paid on the relay's site.
    nonisolated static let planPath = "/usage#plan"

    /// Ask the relay what it offers, then call `show`, unless the window was closed meanwhile.
    func readOffer(_ show: @escaping @MainActor (RelayOffer) -> Void) {
        let ask = system.relayOffer
        offerRead?.cancel()
        offerRead = Task.detached(priority: .userInitiated) {
            let offer = ask() ?? .unknown
            await MainActor.run { if !Task.isCancelled { show(offer) } }
        }
    }

    /// The page where the chosen plan is paid.
    var paymentPage: String { (facts.relayURL ?? RelayConsoleText.defaultRelayURL) + Self.planPath }
}
