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
// ABOUTME: What differs in an RFB session when a guest watches: what is dropped, what is limited, and what they are shown.
// ABOUTME: Every difference between a guest and the owner's own viewer is here or in GuestWatchPolicy.

import Foundation
import HelperLib

extension RFBClientSession {

    /// Handle what a guest's page sent: nothing that reaches the phone, and a
    /// costly request once the share's budget has room for it. One that must
    /// wait is carried out later, never lost: a page whose decoder failed must
    /// still get a picture.
    func handleFromGuest(_ message: RFBClientMessage) {
        switch GuestWatchPolicy.verdict(on: message) {
        case .drop: return
        case .handle: carryOut(message)
        case .handleWithinBudget:
            let first = deferredFromGuest.isEmpty
            deferredFromGuest.removeAll { GuestWatchPolicy.replaces(message, $0) }
            deferredFromGuest.append(message)
            if first { carryOutDeferred() }
        }
    }

    /// Carry out the waiting requests the budget has room for, and come back for the rest.
    private func carryOutDeferred() {
        guard let budget = principal.guest?.budget else { return }
        while phase == .established, let next = deferredFromGuest.first {
            if let wait = budget.take() {
                queue.asyncAfter(deadline: .now() + wait) { [weak self] in self?.carryOutDeferred() }
                return
            }
            deferredFromGuest.removeFirst()
            if case .setEncodings(let encodings) = next {
                carryOut(.setEncodings(GuestWatchPolicy.encodings(encodings)))
            } else {
                carryOut(next)
            }
        }
    }

    /// Whether the client may be sent pixels. The protocol lets a server send
    /// them uncompressed to any client; a guest must have named another way.
    var mayTakePixels: Bool {
        principal.guest == nil || !capabilities.pixelEncodings.isEmpty
    }

    /// The frame that gives the picture its size. A guest waits while the Mac
    /// shows another window than the iPhone, and does not learn its size.
    var firstFrame: WindowFrame? {
        guard principal.guest == nil || hub.shows(to: principal) else { return nil }
        return hub.latestFrame
    }

    /// The status this client is told.
    var shownStatus: RFBMirroirStatus {
        principal.guest == nil ? hub.status : GuestWatchPolicy.status(hub.status)
    }

    /// The title this client is told.
    var shownName: String { ViewerHub.desktopName(for: shownStatus) }

    /// Whether another whole picture may be asked of the encoder, which every viewer is then sent.
    func mayAskKeyframe() -> Bool {
        principal.guest.map { $0.budget.take() == nil } ?? true
    }

    /// Whether a pixel update must wait: a guest who does not read fast enough is sent nothing more for now.
    var mustWaitToSend: Bool { principal.guest != nil && isBackedUp }

    /// Send a few bytes now and then while a guest's page is open.
    func keepGuestAlive() {
        guard principal.guest != nil else { return }
        queue.asyncAfter(deadline: .now() + guestKeepAlive) { [weak self] in
            guard let self, phase == .established else { return }
            transport.keepAlive()
            keepGuestAlive()
        }
    }
}
