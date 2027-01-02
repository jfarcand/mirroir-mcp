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
// ABOUTME: What a guest may send and what they are shown. Decided on the Mac, whatever their page asks for.
// ABOUTME: Pure. Anything not listed here as allowed is dropped before it reaches the phone or the other viewers.

import Foundation

/// The rules of a watch-only session.
enum GuestWatchPolicy {

    /// What to do with a message.
    enum Verdict: Equatable {
        case handle
        /// Costs the Mac work: handled when the share's budget has room for it.
        case handleWithinBudget
        /// It would reach the phone, or change what others see.
        case drop
    }

    /// Longest WebSocket message taken from a guest, whose page sends a few dozen bytes at a time.
    static let maxMessageBytes = 16 * 1024

    static func verdict(on message: RFBClientMessage) -> Verdict {
        switch message {
        case .framebufferUpdateRequest(let incremental, _):
            return incremental ? .handle : .handleWithinBudget
        case .setEncodings, .setPixelFormat:
            return .handleWithinBudget
        case .keyEvent, .pointerEvent, .clientCutText, .setDesktopSize:
            return .drop
        }
    }

    /// `encodings` without uncompressed pixels, which one guest could ask for
    /// to use up the owner's connection. A session that is left with no pixel
    /// encoding is sent no pixels at all (`RFBClientSession.mayTakePixels`).
    static func encodings(_ encodings: [Int32]) -> [Int32] {
        encodings.filter { $0 != RFBEncoding.raw }
    }

    /// Whether `later` makes `earlier` of no use while both wait.
    static func replaces(_ later: RFBClientMessage, _ earlier: RFBClientMessage) -> Bool {
        switch (later, earlier) {
        case (.setEncodings, .setEncodings), (.setPixelFormat, .setPixelFormat),
             (.framebufferUpdateRequest, .framebufferUpdateRequest): return true
        default: return false
        }
    }

    /// The status a guest is told: whether the picture is paused. Not whether
    /// an agent drives, who has the Mac's focus, or what was refused to whom.
    static func status(_ status: RFBMirroirStatus) -> RFBMirroirStatus {
        RFBMirroirStatus(agentDriving: false, hostFocusBorrowed: false, dragMode: status.dragMode,
                         paused: status.paused, inputRefusal: nil)
    }
}
