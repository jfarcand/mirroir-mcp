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

    /// Whether `message` goes on to be handled. For a guest: nothing that
    /// reaches the phone, and costly requests only while their budget lasts.
    func isAllowed(_ message: RFBClientMessage) -> Bool {
        guard let guest = principal.guest else { return true }
        switch GuestWatchPolicy.verdict(on: message) {
        case .handle: return true
        case .drop: return false
        case .handleWithinBudget:
            // Asking again and again is not what the page does, and waiting would leave it without a picture.
            guard guest.budget.take() else {
                close(reason: "a guest's page asked for too much")
                return false
            }
            return true
        }
    }

    /// What the client can take, or nil, with the client closed, when a guest's page takes only what guests are not sent.
    func acceptedCapabilities(_ encodings: [Int32]) -> RFBClientCapabilities? {
        guard principal.guest != nil else {
            DebugLog.persist("viewer", "\(kind) client \(clientID) encodings: \(encodings)")
            return RFBClientCapabilities(encodings: encodings)
        }
        let accepted = RFBClientCapabilities(encodings: GuestWatchPolicy.encodings(encodings))
        guard accepted.openH264 || !accepted.pixelEncodings.isEmpty else {
            close(reason: "a guest's page takes uncompressed pixels only")
            return nil
        }
        return accepted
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
        principal.guest?.budget.take() ?? true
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
