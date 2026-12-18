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
// ABOUTME: CLI command that enrols this Mac with a relay, shows the enrolment and answers a certificate alarm: `relay enroll`,
// ABOUTME: `relay status`, `relay trust-certificate`. With no token it pairs; a token is never stored, printed or logged.

import Darwin
import Foundation
import HelperLib

/// `mirroir-mcp relay enroll --relay <url> [--token <token> | --token-stdin] [--ca-file <path>] [--new-key]`
/// and `mirroir-mcp relay status`. With no token, `enroll` pairs this Mac with an account on the relay.
enum RelayCommand {

    /// The word after `mirroir-mcp`.
    static let commandName = "relay"
    static let relayOption = "--relay"
    static let tokenOption = "--token"
    static let tokenStdinOption = "--token-stdin"
    static let caFileOption = "--ca-file"
    static let newKeyOption = "--new-key"
    /// The environment variable the token is read from when no option gives it.
    static let tokenVariable = "MIRROIR_RELAY_TOKEN"

    /// Where the enrolment token comes from.
    enum TokenSource: Equatable {
        case argument(String)
        case standardInput
        case environment
        /// No token: this Mac pairs with an account on the relay, which delivers one.
        case pairing
    }

    /// What `relay enroll` was asked.
    struct Enrol: Equatable {
        let endpoint: RelayEndpoint
        let token: TokenSource
        /// A PEM file of CA certificates for a relay whose certificate a private authority issued.
        let caFile: String?
        /// Enrol with a new device key, which replaces the old one once the relay has accepted it.
        let newKey: Bool
    }

    enum Action: Equatable {
        /// No verb: the terminal app that sets up the relay and shows its live panel.
        case console
        case enrol(Enrol)
        case status
        /// Accept the certificate of an alarm, named by the start of its SHA-256.
        case trustCertificate(String)
    }

    /// Why an accepted command line could not be carried out.
    enum Failure: LocalizedError, Equatable {
        case noToken
        case tokenTooLong(Int)
        case noTerminalToPair
        case alreadyEnrolled(url: String, hostname: String)
        case pairingNeedsPort443(url: String)
        case notConfirmed
        /// Nobody answered the confirmation within that many seconds.
        case noAnswer(seconds: Int)
        case enrolmentRefusedAfterPairing

        var errorDescription: String? {
            switch self {
            case .noToken:
                return "No enrolment token: give \(tokenOption) <token>, pipe it with \(tokenStdinOption), "
                    + "or set \(tokenVariable)."
            case .tokenTooLong(let count):
                return "The enrolment token is \(count) bytes; a relay takes at most \(RelayTunnelLimits.maxToken)."
            case .noTerminalToPair: return RelayPairingText.noTerminal
            case .alreadyEnrolled(let url, let hostname): return RelayPairingText.alreadyEnrolled(url: url, hostname: hostname)
            case .pairingNeedsPort443(let url): return RelayPairingText.needsPort443(url: url)
            case .notConfirmed: return RelayPairingText.notConfirmed
            case .noAnswer(let seconds): return RelayPairingText.noAnswer(within: seconds)
            case .enrolmentRefusedAfterPairing: return RelayPairingText.enrolmentRefused
            }
        }
    }

    /// What `run` needs from the system; tests pass their own.
    struct Environment {
        var directory: String = RelayEnrolmentStore.defaultDirectory
        var keyStore: any RelayDeviceKeyStoring = RelayDeviceKeyStore()
        var variables: [String: String] = ProcessInfo.processInfo.environment
        var readLine: () -> String? = { Swift.readLine(strippingNewline: true) }
        var dialer: (String?) throws -> any RelayTransportDialing = { try RelayWebSocketDialer(trustedCAFile: $0) }
        var scheduler: any RelayScheduling = RelaySystemScheduler()
        var now: () -> Date = { Date() }
        /// The public listener's certificate, which status reports for the assigned hostname.
        var certificatePath: String = EnvConfig.serveTLSCertificate
        /// Where serve's ACME manager keeps its state.
        var acmeDirectory: String = ACMEStore.defaultDirectory
        /// Opens the pairing requests' connection to a relay, with the CA file given.
        var pairingExchange: (RelayEndpoint, String?) throws -> any RelayPairingExchanging = {
            try RelayPairingHTTPClient(endpoint: $0, trustedCAFile: $1)
        }
        /// Whether a person can be shown a code and asked a question.
        var isTerminal: () -> Bool = { isatty(STDIN_FILENO) == 1 }
        /// Prints one event of a pairing at once, also when standard output is not a terminal.
        var progress: (RelayPairingProgress) -> Void = {
            print($0.cliText)
            fflush(stdout)
        }
        /// Asks whether the account the relay names is the person's: true pairs, false refuses,
        /// nil is no answer in time. The command line waits for a typed yes on the terminal.
        var confirm: (RelayPairingConfirmation) -> Bool? = RelayPairingConfirmation.typedYes {
            TerminalPrompt.ask($0, timeout: $1)
        }
        /// Writes a line of a pairing to the log file, never to the terminal. The flag marks a verbose line.
        var log: (String, Bool) -> Void = { line, verbose in
            if !verbose || DebugLog.enabled { DebugLog.record(commandName, line) }
        }
        /// This Mac's name, as its owner set it.
        var computerName: () -> String = { Host.current().localizedName ?? "" }
    }

    static var usage: String {
        """
        Usage: mirroir-mcp relay [<command>]

        Reaches serve's public mode through a relay: this Mac dials out and needs no
        inbound port. The relay forwards each client's TLS connection as it is; the
        certificate, the OAuth sign-in and the phone stay on this Mac.

          (no command)          Open the terminal app: it pairs this Mac, gets its
                                certificate, starts the agent, then shows the phone, the
                                relay, the clients asking for access and those allowed.
                                Without a terminal it prints the steps to run instead.

          enroll \(relayOption) <url>   Enrol this Mac with the relay at <url>, e.g.
                                https://relay.example: by pairing with your account
                                there, or with a one-time token from its operator. With no
                                token it shows an address, a code and a fingerprint, and
                                waits for you to approve them on the relay's site. Makes
                                this Mac's device key in the Secure Enclave (Apple silicon
                                or a T2 chip), and stores the hostname the relay assigns in
                                \(RelayEnrolmentStore.defaultDirectory).
              \(tokenOption) <token>   The token. It ends up in your shell history; prefer:
              \(tokenStdinOption)     Read the token from standard input, or set \(tokenVariable).
              \(caFileOption) <path>   PEM certificates trusted for a relay whose certificate a
                                private authority issued, instead of the system roots.
              \(newKeyOption)         Enrol with a new device key: needed after this Mac was
                                revoked. The old key is kept until the relay has accepted
                                the new one.
          status                Show the relay, the assigned hostname, the device key, the
                                certificate and what the certificate watch found.
          \(RelayTrustCertificate.verb) <sha256-prefix>
                                Accept a certificate the watch raised an alarm for as yours,
                                named by the start of its SHA-256 as status shows it.
        """
    }

    /// Parse the arguments after `relay`.
    ///
    /// - Throws: `CLIArgumentError`, or the relay URL's parse error.
    static func parseArguments(_ args: [String]) throws -> Action {
        guard let verb = args.first else { return .console }
        let rest = Array(args.dropFirst())
        switch verb {
        case "enroll":
            return .enrol(try parseEnrol(rest))
        case "status":
            if let stray = rest.first { throw CLIArguments.unrecognized(stray, command: commandName) }
            return .status
        case RelayTrustCertificate.verb:
            guard let prefix = rest.first else {
                throw CLIArgumentError.missingArgument("the start of the certificate's SHA-256", command: commandName)
            }
            if let stray = rest.dropFirst().first { throw CLIArguments.unrecognized(stray, command: commandName) }
            return .trustCertificate(prefix)
        case relayOption, tokenOption, tokenStdinOption, caFileOption, newKeyOption:
            throw missingCommand
        default:
            throw CLIArguments.unrecognized(verb, command: commandName)
        }
    }

    private static var missingCommand: CLIArgumentError {
        .missingArgument("a command: enroll, status or \(RelayTrustCertificate.verb)", command: commandName)
    }

    private static func parseEnrol(_ args: [String]) throws -> Enrol {
        var url: String?
        var token: TokenSource = .environment
        var caFile: String?
        var newKey = false
        var index = 0
        func value(for flag: String) throws -> String {
            index += 1
            guard index < args.count, !args[index].hasPrefix("-") else {
                throw CLIArgumentError.missingValue(flag: flag)
            }
            return args[index]
        }
        while index < args.count {
            let argument = args[index]
            switch argument {
            case relayOption: url = try value(for: argument)
            case tokenOption: token = .argument(try value(for: argument))
            case tokenStdinOption: token = .standardInput
            case caFileOption: caFile = (try value(for: argument) as NSString).expandingTildeInPath
            case newKeyOption: newKey = true
            // Named without its value, so a token written this way is not echoed.
            case _ where argument.hasPrefix(tokenOption + "="): throw CLIArgumentError.missingValue(flag: tokenOption)
            default: throw CLIArguments.unrecognized(argument, command: commandName)
            }
            index += 1
        }
        guard let url else {
            throw CLIArgumentError.missingArgument("\(relayOption) <url>", command: commandName)
        }
        return Enrol(endpoint: try RelayEndpoint(url), token: token, caFile: caFile, newKey: newKey)
    }

    /// Run `relay`. Returns 0, 1 when the action failed, or the usage exit code.
    static func run(arguments: [String], environment: Environment = Environment()) -> Int32 {
        let action: Action
        do {
            action = try parseArguments(arguments)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }
        if action == .console { return RelayConsole.run() }
        do {
            print(try perform(action, environment: environment))
            return 0
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    /// Carry out `action`, and return what to print. The token is in none of it.
    ///
    /// - Throws: `Failure`, `RelayPairer.Failure`, `RelayEnroller.Failure`, or a key store or file error.
    static func perform(_ action: Action, environment: Environment) throws -> String {
        switch action {
        case .console:
            // Carried out without a screen, the terminal app is its manual steps.
            return RelayConsoleText.manualSteps()
        case .status:
            return try status(environment)
        case .trustCertificate(let prefix):
            return try RelayTrustCertificate.trust(prefix: prefix, directory: environment.directory,
                                                   now: environment.now())
        case .enrol(let request):
            // The device key can only be made in the Secure Enclave: a Mac without one stops here.
            guard environment.keyStore.canCreateKeys else { throw SecureEnclaveKey.KeyError.unavailable }
            if isPairing(request.token, environment: environment) {
                return try RelayEnrolPairing.enrol(request, environment: environment)
            }
            let token = try token(from: request.token, environment: environment)
            let dialer = try environment.dialer(request.caFile)
            try finishInterruptedPromotion(environment)
            let key = try deviceKey(newKey: request.newKey, environment: environment)
            return try enrol(request, token: token, key: key, dialer: dialer, environment: environment)
        }
    }

    /// Whether `source` names no token at all: no option, and no variable in the environment.
    /// A variable that is set and empty is still a token source, and fails as one.
    static func isPairing(_ source: TokenSource, environment: Environment) -> Bool {
        switch source {
        case .pairing: return true
        case .environment: return environment.variables[tokenVariable] == nil
        case .argument, .standardInput: return false
        }
    }

    /// A --new-key enrolment the relay accepted, cut short before its last step, is finished first.
    static func finishInterruptedPromotion(_ environment: Environment) throws {
        if let record = try RelayEnrolmentStore.load(from: environment.directory) {
            _ = try environment.keyStore.enrolledKey(thumbprint: record.keyThumbprint)
        }
    }

    /// The key an enrolment uses, made when its slot is empty.
    ///
    /// The key is stored before the first request leaves: an enrolment whose answer is lost is found again by it.
    /// A new key waits beside the active one, which keeps working until the relay has accepted the new one.
    static func deviceKey(newKey: Bool, environment: Environment) throws -> any RelayDeviceKey {
        let slot: RelayKeySlot = newKey ? .candidate : .active
        return try environment.keyStore.existingKey(slot) ?? environment.keyStore.createKey(slot)
    }

    /// Send ENROL with `token`, store the record, and return what to print.
    static func enrol(_ request: Enrol, token: [UInt8], key: any RelayDeviceKey, dialer: any RelayTransportDialing,
                      environment: Environment) throws -> String {
        let setup = RelayTunnelSetup(
            endpoint: request.endpoint, key: key,
            dependencies: .init(dialer: dialer, localTarget: NoLocalTarget(), scheduler: environment.scheduler),
            proxyHeader: false, random: { TimeInterval.random(in: $0) })
        let ready = try RelayEnroller.enrol(token: token, setup: setup)
        try RelayEnrolmentStore.save(
            RelayEnrolment(relayURL: request.endpoint.url, deviceHostname: ready.deviceHostname,
                           trustedCAFile: request.caFile, keyThumbprint: RelayTunnelSignature.thumbprintText(of: key),
                           enrolledAt: environment.now()),
            to: environment.directory)
        // The record names the new key, so a promotion cut short here is finished by the next command.
        if request.newKey { try environment.keyStore.promoteCandidate() }
        return """
            Enrolled with \(request.endpoint.url).

            This Mac's address through the relay: https://\(ready.deviceHostname)

            Serve it with a certificate for that name:
                mirroir-mcp serve --relay --public-url https://\(ready.deviceHostname)
            """
    }

    /// The token's bytes, with surrounding whitespace dropped.
    static func token(from source: TokenSource, environment: Environment) throws -> [UInt8] {
        let raw: String?
        switch source {
        case .argument(let value): raw = value
        case .standardInput: raw = environment.readLine()
        case .environment: raw = environment.variables[tokenVariable]
        case .pairing: raw = nil
        }
        let token = Array((raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard !token.isEmpty else { throw Failure.noToken }
        guard token.count <= RelayTunnelLimits.maxToken else { throw Failure.tokenTooLong(token.count) }
        return token
    }

    private static func status(_ environment: Environment) throws -> String {
        let enrolment = try RelayEnrolmentStore.load(from: environment.directory)
        if let enrolment { _ = try environment.keyStore.enrolledKey(thumbprint: enrolment.keyThumbprint) }
        let key = try environment.keyStore.existingKey(.active)
        var keyLines: [String]
        if let key {
            let place = key.isInSecureEnclave ? "Secure Enclave" : "a private file"
            keyLines = ["Device key: \(place), thumbprint \(RelayTunnelSignature.thumbprintText(of: key))"]
        } else {
            keyLines = ["Device key: none"]
        }
        if try environment.keyStore.existingKey(.candidate) != nil {
            keyLines.append("A new device key waits for its enrolment: run `relay enroll \(newKeyOption)` again.")
        }
        guard let enrolment else {
            return (["Not enrolled with a relay. Run `mirroir-mcp relay enroll \(relayOption) <url>`."] + keyLines)
                .joined(separator: "\n")
        }
        var lines = [
            "Relay: \(enrolment.relayURL)",
            "This Mac's address: https://\(enrolment.deviceHostname)",
            "Enrolled: \(ISO8601DateFormatter().string(from: enrolment.enrolledAt))",
        ] + keyLines
        if let file = enrolment.trustedCAFile { lines.insert("Relay CA file: \(file)", at: 1) }
        if let key, RelayTunnelSignature.thumbprintText(of: key) != enrolment.keyThumbprint {
            lines.append("The device key is not the one that enrolled: enrol again.")
        } else if let key, !key.isInSecureEnclave {
            lines.append(environment.keyStore.keyReplacementAdvice(relayURL: enrolment.relayURL))
        }
        lines.append(RelayTunnelState.statusLine(in: environment.directory, now: environment.now()))
        let facts = RelayCertificateReport.facts(certificatePath: environment.certificatePath,
                                                 hostname: enrolment.deviceHostname,
                                                 stateDirectory: environment.acmeDirectory, now: environment.now())
        lines += RelayCertificateReport.lines(facts, certificatePath: environment.certificatePath,
                                              hostname: enrolment.deviceHostname, now: environment.now())
        lines += CertificateWatchReport.lines(CertificateWatchState.load(from: environment.directory)
                                                  .flatMap { $0.hostname == enrolment.deviceHostname ? $0 : nil },
                                              hostname: enrolment.deviceHostname, now: environment.now())
        return lines.joined(separator: "\n")
    }
}
