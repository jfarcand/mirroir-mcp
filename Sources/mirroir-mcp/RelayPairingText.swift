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
// ABOUTME: Every sentence a pairing shows a person and every line it writes to the log, in one place.
// ABOUTME: Pure. A line is built from numbers, closed sets and this Mac's own values; none takes text a relay sent, but the two codes it must show.

import Foundation

/// The words of a pairing.
enum RelayPairingText {

    private static let secondsPerMinute = 60
    static let tokenOptions = "\(RelayCommand.tokenStdinOption), \(RelayCommand.tokenOption) <token> or \(RelayCommand.tokenVariable)"

    // MARK: - Shown

    /// What a person does to pair, shown once the relay has answered with a code.
    static func instructions(host: String, grant: RelayPairingGrant, fingerprint: String) -> String {
        """
        Pair this Mac with your account at \(host).

          1. Open   \(grant.verificationURI)   and sign in.
          2. Type this code:   \(grant.userCode)
          3. Check that the page shows this fingerprint:   \(fingerprint)

        The code is good for \(duration(grant.lifetime)). Waiting for you to approve it there.
        """
    }

    /// `seconds` as a person reads it: whole minutes when it is a number of them.
    static func duration(_ seconds: Int) -> String {
        guard seconds >= secondsPerMinute, seconds % secondsPerMinute == 0 else { return "\(seconds) s" }
        let minutes = seconds / secondsPerMinute
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    /// The hour and minute of `date` on this Mac's clock.
    static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    /// Why the relay refused, by its status alone.
    static func refusal(status: Int) -> String {
        status == RelayPairingResponse.tooManyRequests
            ? "The relay is limiting requests." : "The relay cannot answer for the moment."
    }

    static func pollRefused(status: Int, wait: Int) -> String {
        "\(refusal(status: status)) Next try in \(wait) s. The code above is still good: do not type it again."
    }

    static func pollUnreachable(wait: Int) -> String {
        "The relay could not be reached. Next try in \(wait) s. The code above is still good."
    }

    /// A refusal whose wait passes the code's lifetime: no poll can follow it.
    static func pollOutlasted(status: Int, wait: Int, endsIn: Int, after: String) -> String {
        "\(refusal(status: status)) It asks this Mac to wait \(wait) s, longer than the code lasts. "
            + "Do not type the code: this Mac can no longer use it. "
            + "This command ends in \(endsIn) s; run it again after \(after)."
    }

    static func startRefused(status: Int, wait: Int) -> String {
        "\(refusal(status: status)) There is no code yet. Next try in \(wait) s."
    }

    static func storedWait(_ wait: Int) -> String {
        "The relay asked this Mac to wait. Next try in \(wait) s."
    }

    /// The question that ends a pairing. The three values are cleaned before they come here.
    static func confirmation(accountName: String, provider: String, host: String) -> String {
        """
        The relay says this pairing was approved by:

            \(accountName) (\(provider)), at \(host)

        The relay supplies that name; this Mac cannot check it.
        Pair this Mac with that account? Type yes to pair:\u{20}
        """
    }

    // MARK: - Ends

    private static func status(_ status: Int, _ code: RelayPairingErrorCode) -> String {
        code.isKnown ? "HTTP \(status) (\(code.logName))" : "HTTP \(status)"
    }

    static func describe(_ failure: RelayPairer.Failure) -> String {
        switch failure {
        case .relayHasNoAccounts:
            return "This relay has no accounts, so it cannot pair. Enrol with a one-time token from its operator: "
                + "\(tokenOptions)."
        case .startStopped(let code, let name):
            return "The pairing could not start: the relay answered \(status(code, name))."
        case .startUnreadable:
            return "The pairing could not start: the relay's answer could not be read."
        case .verificationURIRefused(let host):
            return "The relay named a sign-in page that is not on \(host). Nothing was paired."
        case .startOutlasted(let status, let notBefore):
            let again = "Run the command again after \(clock(notBefore))."
            return status == RelayPairingResponse.tooManyRequests
                ? "The relay is limiting requests and asks this Mac to wait. \(again)"
                : "The relay cannot answer for the moment. \(again)"
        case .certificateInvalid(let detail):
            return "The relay's certificate did not validate (\(detail)). Nothing was sent."
        case .unreachable(let detail):
            return "The relay could not be reached: \(detail)."
        case .ended(let outcome, let host):
            return describe(outcome, host: host)
        }
    }

    private static func describe(_ outcome: RelayPairingSession.Outcome, host: String) -> String {
        switch outcome {
        case .approved:
            return "The pairing was approved."
        case .denied:
            return "The pairing was denied in the browser. Nothing was enrolled."
        case .expired:
            return "The code was not approved in time. Do not type it any more. Run the command again for a new one."
        case .unknownPairing:
            return "The relay no longer knows this pairing (HTTP \(RelayPairingResponse.badRequest), "
                + "\(RelayPairingErrorCode.invalidGrant.logName)). Run the command again."
        case .stopped(let code, let name):
            return "The pairing failed: the relay answered \(status(code, name))."
        case .unreadableApproval:
            return "The pairing failed: the relay's answer could not be read."
        case .relayNamedAnotherHost:
            return "The relay answered for another name than \(host). Nothing was enrolled."
        case .certificateInvalid(let detail):
            return "The relay's certificate did not validate (\(detail)). Nothing more was sent."
        }
    }

    static func alreadyEnrolled(url: String, hostname: String) -> String {
        "This Mac is already enrolled with \(url) as \(hostname). After a revocation, run the command again "
            + "with \(RelayCommand.newKeyOption)."
    }

    static let noTerminal = "No enrolment token was given, and pairing needs a terminal. Run the command in a "
        + "terminal, or give \(RelayCommand.tokenOption) <token>, \(RelayCommand.tokenStdinOption) or "
        + "\(RelayCommand.tokenVariable)."

    static func needsPort443(url: String) -> String {
        "Pairing needs a relay on port \(ResourceIdentifier.defaultPort), and \(url) names another. "
            + "Enrol with a token: \(tokenOptions)."
    }

    static let notConfirmed = "Not confirmed. Nothing was enrolled."

    static func noAnswer(within seconds: Int) -> String {
        "No answer in \(duration(seconds)). Nothing was enrolled."
    }

    static let enrolmentRefused = "The relay refused the enrolment and does not say why. Check your devices on "
        + "the relay's site, then run the command again."

    // MARK: - Logged

    static func logStart(host: String) -> String { "pairing: start request to \(host)" }

    static func logStoredWait(_ wait: Int) -> String {
        "pairing: an earlier refusal asks this Mac to wait; start request in \(wait) s"
    }

    static func logStartRefused(status: Int, retryAfter: RetryAfterReading, code: RelayPairingErrorCode,
                                wait: Int) -> String {
        "pairing start refused: HTTP \(status), Retry-After \(retryAfter.logForm), code \(code.logName); "
            + "next request in \(wait) s"
    }

    static func logStartStopped(status: Int, code: RelayPairingErrorCode) -> String {
        "pairing start stopped: HTTP \(status), code \(code.logName)"
    }

    static let logStartUnreadable = "pairing start stopped: HTTP \(RelayPairingResponse.ok), the answer could not be read"
    static let logVerificationURIRefused = "pairing start stopped: the sign-in page named is not on the relay's host"
    static let logNoAnswerAtStart = "pairing start failed: no answer"
    static let logCertificate = "pairing stopped: the relay's certificate did not validate"
    static let logWaitNotStored = "pairing: the wait could not be stored for the next run"

    static func logGrant(lifetime: Int, interval: Int) -> String {
        "pairing: code received, good for \(lifetime) s, interval \(interval) s"
    }

    static func logWaitPastLifetime(_ wait: Int) -> String {
        "pairing: the wait of \(wait) s passes the code's lifetime; no request follows"
    }

    static let logApproved = "pairing approved at the relay; asking for the confirmation here"
    static let logConfirmed = "pairing confirmed; enrolling"
    static let logNotConfirmed = "pairing not confirmed; nothing enrolled"

    /// The log line of one poll's answer, and whether it is written only when verbose logging is on.
    static func log(_ event: RelayPairingSession.Event) -> (line: String, verbose: Bool) {
        switch event {
        case .pending(let reused):
            return ("pairing poll: HTTP \(RelayPairingResponse.badRequest), code "
                + "\(RelayPairingErrorCode.authorizationPending.logName), \(reused ? "reused" : "new") connection", true)
        case .slowDown(let interval):
            return ("pairing poll: \(RelayPairingErrorCode.slowDown.logName), interval now \(interval) s", false)
        case .refused(let status, let retryAfter, let code, let wait, _):
            return ("pairing poll refused: HTTP \(status), Retry-After \(retryAfter.logForm), code \(code.logName); "
                + "next request in \(wait) s", false)
        case .unreachable(let wait, _):
            return ("pairing poll failed: no answer; next request in \(wait) s", false)
        case .ended(let outcome):
            return (log(outcome), false)
        }
    }

    private static func log(_ outcome: RelayPairingSession.Outcome) -> String {
        switch outcome {
        case .approved: return logApproved
        case .denied: return stopped(RelayPairingResponse.badRequest, .accessDenied)
        case .expired: return stopped(RelayPairingResponse.badRequest, .expiredToken)
        case .unknownPairing: return stopped(RelayPairingResponse.badRequest, .invalidGrant)
        case .stopped(let status, let code): return stopped(status, code)
        case .unreadableApproval: return "pairing stopped: HTTP \(RelayPairingResponse.ok), the answer could not be read"
        case .relayNamedAnotherHost:
            return "pairing stopped: HTTP \(RelayPairingResponse.ok), the relay answered for another name"
        case .certificateInvalid: return logCertificate
        }
    }

    private static func stopped(_ status: Int, _ code: RelayPairingErrorCode) -> String {
        "pairing stopped: HTTP \(status), code \(code.logName)"
    }
}
