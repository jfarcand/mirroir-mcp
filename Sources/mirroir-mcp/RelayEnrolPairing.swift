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
// ABOUTME: `relay enroll` with no token: pair this Mac with an account on the relay, ask its owner to confirm the account, then enrol.
// ABOUTME: Nothing is enrolled without a typed yes, and the token the pairing delivers goes to the tunnel's ENROL and nowhere else.

import Foundation
import HelperLib

/// The pairing branch of `relay enroll`.
enum RelayEnrolPairing {

    /// The only answer that pairs.
    static let yes = "yes"
    /// The longest name of an account or a provider shown in the confirmation.
    static let maxShownName = 128

    /// Pair, confirm and enrol. Every check that needs no network runs before the first request.
    ///
    /// - Throws: `RelayCommand.Failure`, `RelayPairer.Failure`, `RelayEnroller.Failure`, or a
    ///   key store or file error.
    static func enrol(_ request: RelayCommand.Enrol, environment: RelayCommand.Environment) throws -> String {
        guard environment.isTerminal() else { throw RelayCommand.Failure.noTerminalToPair }
        guard request.endpoint.port == ResourceIdentifier.defaultPort else {
            throw RelayCommand.Failure.pairingNeedsPort443(url: request.endpoint.url)
        }
        // A CA file that cannot be read fails here, before anything is made or sent.
        let dialer = try environment.dialer(request.caFile)
        try RelayCommand.finishInterruptedPromotion(environment)
        // An enrolled key cannot pair again: the relay would take the pairing and refuse the enrolment.
        if !request.newKey, let record = try RelayEnrolmentStore.load(from: environment.directory),
           record.relayURL == request.endpoint.url {
            throw RelayCommand.Failure.alreadyEnrolled(url: record.relayURL, hostname: record.deviceHostname)
        }
        let key = try RelayCommand.deviceKey(newKey: request.newKey, environment: environment)
        let approval = try RelayPairer.pair(
            endpoint: request.endpoint, key: key,
            deviceName: RelayPairingRequest.deviceName(from: environment.computerName()),
            dependencies: .init(exchange: try environment.pairingExchange(request.endpoint, request.caFile),
                                scheduler: environment.scheduler, now: environment.now,
                                directory: environment.directory, show: environment.show, log: environment.log))
        try confirm(approval, host: request.endpoint.host, environment: environment)
        do {
            return try RelayCommand.enrol(request, token: approval.enrolmentToken.reveal(), key: key, dialer: dialer,
                                          environment: environment)
        } catch RelayEnroller.Failure.tokenRefused {
            throw RelayCommand.Failure.enrolmentRefusedAfterPairing
        }
    }

    /// Show the account the relay names and wait, for as long as the token lives, for a typed yes.
    ///
    /// - Throws: `RelayCommand.Failure.notConfirmed` or `.noAnswer`.
    private static func confirm(_ approval: RelayPairingApproval, host: String,
                                environment: RelayCommand.Environment) throws {
        let prompt = RelayPairingText.confirmation(
            accountName: TerminalText.clean(approval.accountName, max: maxShownName),
            provider: TerminalText.clean(approval.accountProvider, max: maxShownName), host: host)
        guard let answer = environment.ask(prompt, TimeInterval(approval.tokenLifetime)) else {
            environment.log(RelayPairingText.logNotConfirmed, false)
            throw RelayCommand.Failure.noAnswer(seconds: approval.tokenLifetime)
        }
        guard answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == yes else {
            environment.log(RelayPairingText.logNotConfirmed, false)
            throw RelayCommand.Failure.notConfirmed
        }
        environment.log(RelayPairingText.logConfirmed, false)
    }
}
