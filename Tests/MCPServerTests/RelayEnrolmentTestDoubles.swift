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
// ABOUTME: Test doubles of an enrolment for the `relay` command's tests: a key store in memory and a relay that applies its handshake rules.
// ABOUTME: Doubles, because a test must see the order of what the command stores and which token reaches the relay's AUTH frame.

import Foundation
import XCTest
@testable import mirroir_mcp

/// A key store in memory. Stands in for the key files, so a test can see the order of what the command does.
final class InMemoryKeyStore: RelayDeviceKeyStoring, @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    private let lock = NSLock()
    private var keys: [RelayKeySlot: InMemoryDeviceKey] = [:]
    private var log: [String] = []

    /// False plays a Mac without a Secure Enclave.
    let canCreateKeys: Bool

    init(canCreateKeys: Bool = true) {
        self.canCreateKeys = canCreateKeys
    }

    var events: [String] { lock.withLock { log } }
    var current: InMemoryDeviceKey? { key(.active) }
    func key(_ slot: RelayKeySlot) -> InMemoryDeviceKey? { lock.withLock { keys[slot] } }

    func existingKey(_ slot: RelayKeySlot) throws -> (any RelayDeviceKey)? { key(slot) }

    func createKey(_ slot: RelayKeySlot) throws -> any RelayDeviceKey {
        let made = InMemoryDeviceKey()
        lock.withLock {
            keys[slot] = made
            log.append("create \(slot.rawValue)")
        }
        return made
    }

    func deleteKey(_ slot: RelayKeySlot) throws {
        lock.withLock {
            keys[slot] = nil
            log.append("delete \(slot.rawValue)")
        }
    }

    func promoteCandidate() throws {
        lock.withLock {
            guard let candidate = keys.removeValue(forKey: .candidate) else { return }
            keys[.active] = candidate
            log.append("promote")
        }
    }
}

/// A relay that follows its handshake rules for one dial after another.
final class EnrolmentRelay: @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    private let lock = NSLock()
    private var relay = TestRelay()
    private var hellos: [ObjectIdentifier: RelayTunnelFrame.Hello] = [:]
    private var tokens: [[UInt8]] = []

    private var answers = 0

    var presentedTokens: [[UInt8]] { lock.withLock { tokens } }
    /// The operator issues another one-time token.
    func allow(token: [UInt8]) { lock.withLock { _ = relay.validTokens.insert(token) } }
    /// How many AUTH frames have had their answer delivered.
    var answered: Int { lock.withLock { answers } }

    func handle(_ frame: RelayTunnelFrame, _ transport: FakeRelayTransport) {
        switch frame {
        case .hello(let hello):
            transport.deliver(lock.withLock { () -> RelayTunnelFrame in
                hellos[ObjectIdentifier(transport)] = hello
                return relay.challenge
            })
        case .auth(let auth):
            let answer = lock.withLock { () -> RelayTunnelFrame? in
                tokens.append(auth.enrolmentToken)
                return hellos[ObjectIdentifier(transport)].map { relay.answer(hello: $0, auth: auth) }
            }
            if let answer { transport.deliver(answer) }
            if case .goaway? = answer { transport.deliver(.ended(.lost)) }
            lock.withLock { answers += 1 }
        case .goaway:
            transport.deliver(.ended(.lost))
        default:
            break
        }
    }
}

/// Everything `relay enroll` needs to pair against scripts, and a record of what it did.
final class PairingCommandHarness: @unchecked Sendable {
    // @unchecked Sendable: the settings are written before the command runs; what it records is in thread-safe boxes.
    let directory: String
    let scheduler = SteppingScheduler()
    let transcript = PairingTranscript()
    let keyStore = InMemoryKeyStore()
    let relay = EnrolmentRelay()
    let dialer = FakeRelayDialer()
    let exchange: ScriptedPairingExchange
    /// Each question asked, and how long its answer was waited for.
    let prompts = Collected<String>()
    let promptTimeouts = Collected<TimeInterval>()
    /// The CA file of each pairing connection opened, and of each dialer made.
    let exchangesOpened = Collected<String?>()
    let dialersMade = Collected<String?>()
    /// What the person types at the confirmation; nil is no answer in time.
    var answer: String? = "yes"
    var isTerminal = true
    var variables: [String: String] = [:]
    var standardInput: String?
    var computerName = "studio (Mac mini)"
    /// Called when the confirmation is asked, before it is answered.
    var onAsk: (() -> Void)?
    /// Also given every log line, the verbose ones among them.
    var alsoLog: ((String) -> Void)?
    let wallClock = Date(timeIntervalSince1970: 1_800_000_000)

    init(directory: String, answers: [RelayPairingExchangeResult]) {
        self.directory = directory
        exchange = ScriptedPairingExchange(scheduler, answers)
        let relay = relay
        dialer.onDial = { transport, _ in
            transport.onFrame = { frame, transport in relay.handle(frame, transport) }
            DispatchQueue.global().async { transport.deliver(.opened) }
        }
    }

    func environment() -> RelayCommand.Environment {
        var environment = RelayCommand.Environment()
        environment.directory = directory
        environment.keyStore = keyStore
        environment.variables = variables
        environment.readLine = { [self] in standardInput }
        environment.dialer = { [self] caFile in
            dialersMade.add(caFile)
            return dialer
        }
        environment.scheduler = scheduler
        environment.now = { [wallClock] in wallClock }
        environment.pairingExchange = { [self] _, caFile in
            exchangesOpened.add(caFile)
            return exchange
        }
        environment.isTerminal = { [self] in isTerminal }
        environment.progress = transcript.progress
        environment.confirm = RelayPairingConfirmation.typedYes { [self] prompt, timeout in
            prompts.add(prompt)
            promptTimeouts.add(timeout)
            onAsk?()
            return answer
        }
        environment.log = { [self] line, verbose in
            transcript.log(line, verbose: verbose)
            alsoLog?(line)
        }
        environment.computerName = { [self] in computerName }
        return environment
    }

    func action(token: RelayCommand.TokenSource = .environment, url: String = "https://\(TestRelay.hostname)",
                caFile: String? = nil, newKey: Bool = false) throws -> RelayCommand.Action {
        .enrol(.init(endpoint: try RelayEndpoint(url), token: token, caFile: caFile, newKey: newKey))
    }

    func perform(_ action: RelayCommand.Action? = nil) throws -> String {
        try RelayCommand.perform(try action ?? self.action(), environment: environment())
    }
}
