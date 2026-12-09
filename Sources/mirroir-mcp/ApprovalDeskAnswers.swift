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
// ABOUTME: What the approval desk answers each side: opening a request, its page's state, a code its page sent, a wait.
// ABOUTME: Values only; no answer to the browser side holds a code.

import Foundation

extension ApprovalDesk {

    /// How opening a request ended.
    enum Opened: Equatable, Sendable {
        /// Stored; `handle` names it in its page's address.
        case opened(handle: String)
        /// Nobody waits on the Mac: nothing was stored.
        case nobodyWaiting
        /// Every place is taken, or every place of this address. Nothing was
        /// stored and nothing that waited was touched.
        case full
    }

    /// What a request's page is told when it loads.
    enum Outcome: Equatable, Sendable {
        /// Waiting for its code; `triesLeft` wrong codes before it is refused.
        case pending(OAuthAuthorizeEndpoint.Approved, triesLeft: Int)
        /// Its browser sent its code while the owner waited. Returned once.
        case approved(OAuthAuthorizeEndpoint.Approved)
        /// Refused, or dropped before it was approved: another request was
        /// approved, the wait ended, the request ran out of time, or its page
        /// sent too many wrong codes. Returned once.
        case refused(OAuthAuthorizeEndpoint.Approved)
        /// Never existed, gone past its time, already collected, or asked
        /// for by another browser than the one that opened it.
        case gone
    }

    /// What a code a request's page sent did.
    enum Submitted: Equatable, Sendable {
        /// The request has its answer, approved or refused: its page's next
        /// load collects it.
        case answered
        /// Not the request's code; `triesLeft` more before it is refused.
        case wrongCode(OAuthAuthorizeEndpoint.Approved, triesLeft: Int)
        /// No such request for this browser. Nothing was counted.
        case gone
    }

    /// How entering a wait ended.
    enum Entered: Equatable, Sendable {
        case waiting(WaiterID)
        /// Another wait is in progress.
        case busy
    }

    /// What the owner side's hook is told.
    enum Change: Equatable, Sendable {
        /// The waiting requests changed.
        case list
        /// The browser of a request sent its code: `waiter`'s wait ended with that approval.
        case approved(WaiterID, clientName: String, address: String)
        /// The pages sent as many wrong codes as one wait allows: `waiter`'s
        /// wait ended, and every waiting request was refused.
        case tooManyWrongCodes(WaiterID)
    }
}
