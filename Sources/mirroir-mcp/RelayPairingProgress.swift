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
// ABOUTME: What a pairing tells the person while it runs, as data: the code shown, and each wait the relay asks for.
// ABOUTME: The CLI renders each event as the text `relay enroll` always printed; the terminal app turns it into its state.

import Foundation

/// One thing a pairing tells the person at the Mac. Nothing secret is in it: the device code
/// stays in the pairing, and only the user code the person types is shown.
enum RelayPairingProgress: Equatable, Sendable {
    /// The relay answered with a code: open `uri` on the relay `host`, type `code`, compare the fingerprint.
    case codeShown(host: String, uri: String, code: String, lifetime: Int, fingerprint: String)
    /// The relay refused the start request with `status`; the next try is in `wait` seconds.
    case startRefused(status: Int, wait: Int)
    /// An earlier run was asked to wait; the first request goes out in `wait` seconds.
    case storedWait(wait: Int)
    /// A poll found no relay; the next is in `wait` seconds and the code is still good.
    case pollUnreachable(wait: Int)
    /// The relay refused a poll with `status`; the next is in `wait` seconds and the code is still good.
    case pollRefused(status: Int, wait: Int)
    /// The relay asked for a wait longer than the code lives: the pairing ends in `endsIn` seconds,
    /// and a new one may start after the clock time `after`.
    case pollOutlasted(status: Int, wait: Int, endsIn: Int, after: String)

    /// The text `relay enroll` prints for this event.
    var cliText: String {
        switch self {
        case .codeShown(let host, let uri, let code, let lifetime, let fingerprint):
            return RelayPairingText.instructions(host: host, uri: uri, code: code, lifetime: lifetime,
                                                 fingerprint: fingerprint)
        case .startRefused(let status, let wait):
            return RelayPairingText.startRefused(status: status, wait: wait)
        case .storedWait(let wait):
            return RelayPairingText.storedWait(wait)
        case .pollUnreachable(let wait):
            return RelayPairingText.pollUnreachable(wait: wait)
        case .pollRefused(let status, let wait):
            return RelayPairingText.pollRefused(status: status, wait: wait)
        case .pollOutlasted(let status, let wait, let endsIn, let after):
            return RelayPairingText.pollOutlasted(status: status, wait: wait, endsIn: endsIn, after: after)
        }
    }
}

/// The question that ends a pairing: is the account the relay names the person's own?
/// The account and provider are cleaned for a terminal before they come here.
struct RelayPairingConfirmation: Equatable, Sendable {
    let account: String
    let provider: String
    /// The relay's host.
    let host: String
    /// Seconds an answer is waited for: the enrolment token's lifetime.
    let timeout: TimeInterval
}

extension RelayPairingConfirmation {
    /// The command line's way to answer: the question on the terminal, and only a typed
    /// `yes` pairs. `ask` shows a prompt and waits that many seconds for one line, nil when
    /// none came.
    ///
    /// - Returns: true for yes, false for any other answer, nil for no answer in time.
    static func typedYes(ask: @escaping (String, TimeInterval) -> String?) -> (RelayPairingConfirmation) -> Bool? {
        { question in
            let prompt = RelayPairingText.confirmation(accountName: question.account, provider: question.provider,
                                                       host: question.host)
            guard let answer = ask(prompt, question.timeout) else { return nil }
            return answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == RelayEnrolPairing.yes
        }
    }
}
