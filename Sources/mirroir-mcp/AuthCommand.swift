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
// ABOUTME: CLI command `mirroir-mcp auth`: approving an application, the grants applications hold (list, revoke), machine clients.
// ABOUTME: A client secret is printed once and only its hash is stored, under the OAuth state directory.

import Darwin
import Foundation
import HelperLib

/// `mirroir-mcp auth approve`, `auth list`, `auth access`, `auth revoke <grant-id>|--all`
/// and `mirroir-mcp auth client add|list|remove`.
enum AuthCommand {

    /// The word after `mirroir-mcp`.
    static let commandName = "auth"
    /// The verb that waits for an application and approves it.
    static let approveVerb = "approve"
    /// Revokes every grant.
    static let allOption = "--all"
    /// Longest client name accepted, in characters.
    static let maxClientNameLength = 200

    /// What a command line asks for.
    enum Command: Equatable {
        /// Wait on the terminal for an application to ask, and approve it.
        case approve
        /// Read or change the stored state.
        case state(Action)
    }

    /// A command that reads or changes the stored state, and prints its result.
    enum Action: Equatable {
        case addClient(name: String)
        case listClients
        case removeClient(id: String)
        case listGrants
        /// Revoke one grant, or every grant when `grantID` is nil.
        case revoke(grantID: String?)
        /// Let one grant's app do everything, or look only.
        case setAccess(grantID: String, level: CallerRules.Level)
    }

    /// The words after a grant id in `auth access`. Choosing action by action is the menu bar app's.
    static let accessLevels: [(word: String, level: CallerRules.Level)] = [("everything", .everything), ("look-only", .lookOnly)]

    /// Why an accepted command line could not be carried out.
    enum Failure: LocalizedError, Equatable {
        case noSuchClient(String)
        case noSuchGrant(String)

        var errorDescription: String? {
            switch self {
            case .noSuchGrant(let id):
                return "No grant \(id). `mirroir-mcp auth list` shows the grants."
            case .noSuchClient(let id):
                return "No client \(id). `mirroir-mcp auth client list` shows the clients."
            }
        }
    }

    static var usage: String {
        """
        Usage: mirroir-mcp auth <command>

        Manages who may use serve's public mode (OAuth 2.1).

          \(approveVerb)               Wait for an application to ask for access and list it
                                with a code; type that code on its page in your browser
                                to approve it. Browsers that ask to sign in as you, to
                                see and end sharing, are listed too. Needs a running
                                serve in public mode on this Mac.
          list                  List the grants: which application may use the phone, for
                                what, since when, last used, until when at most, and
                                what it may do. The browsers signed in as you follow.
          access <grant-id> \(accessLevels.map(\.word).joined(separator: "|"))
                                Say what one application may do. One you just approved
                                may only look at the screen. The mirroir menu bar app
                                chooses action by action.
          revoke <grant-id>     Withdraw one grant: its tokens stop working and its open
                                viewer sessions close. The application must ask again.
                                With the id of a browser, sign it out.
          revoke \(allOption)          Withdraw every grant, end every share and sign out every
                                browser. Machine clients keep working until removed.
          client add <name>     Make a machine client for unattended use (CI, scripts),
                                allowed the client_credentials grant. Prints its
                                client_id and client_secret once.
          client list           List the registered clients.
          client remove <id>    Remove a client. Its access tokens stop working.
        """
    }

    /// Parse the arguments after `auth`.
    ///
    /// - Throws: `CLIArgumentError` for a command line the command refuses.
    static func parse(_ args: [String]) throws -> Command {
        guard args.first == approveVerb else { return .state(try parseArguments(args)) }
        if let stray = args.dropFirst().first { throw CLIArguments.unrecognized(stray, command: commandName) }
        return .approve
    }

    /// Parse the arguments of a command that reads or changes the stored state.
    ///
    /// - Throws: `CLIArgumentError` for a command line the command refuses.
    static func parseArguments(_ args: [String]) throws -> Action {
        guard let first = args.first else { throw missingCommand }
        switch first {
        case "client":
            return try parseClient(Array(args.dropFirst()))
        case "list":
            if let stray = args.dropFirst().first { throw CLIArguments.unrecognized(stray, command: commandName) }
            return .listGrants
        case "revoke":
            let rest = Array(args.dropFirst())
            guard let target = rest.first else {
                throw CLIArgumentError.missingArgument("a grant id, or \(allOption)", command: commandName)
            }
            guard rest.count == 1 else { throw CLIArguments.unrecognized(rest[1], command: commandName) }
            if target == allOption { return .revoke(grantID: nil) }
            if target.hasPrefix("-") { throw CLIArguments.unrecognized(target, command: commandName) }
            return .revoke(grantID: target)
        case "access":
            let rest = Array(args.dropFirst())
            guard rest.count > 1 else {
                throw CLIArgumentError.missingArgument("a grant id, then " + levelWords, command: commandName)
            }
            guard rest.count == 2 else { throw CLIArguments.unrecognized(rest[2], command: commandName) }
            guard let level = accessLevels.first(where: { $0.word == rest[1] })?.level else {
                throw CLIArgumentError.invalidValue(flag: "access", value: rest[1], expected: levelWords)
            }
            return .setAccess(grantID: rest[0], level: level)
        case allOption:
            throw missingCommand
        default:
            throw CLIArguments.unrecognized(first, command: commandName)
        }
    }

    /// Run `auth`. Returns 0, 1 when the action failed, or the usage exit code.
    ///
    /// - Parameter approve: Runs `auth approve` against the serve whose approval socket is at the path given,
    ///   and whose sharing directory is the second.
    static func run(arguments: [String], directory: String = OAuthStateFile.defaultDirectory,
                    sharing: String = SharingStateFile.defaultDirectory,
                    approve: (String, String) -> Int32 = {
                        ApprovalTerminal.run(opener: ApprovalSocketClient(path: $0), sharing: ShareSocketClient(directory: $1))
                    }) -> Int32 {
        let action: Action
        do {
            switch try parse(arguments) {
            case .approve: return approve(ApprovalSocket.path(in: directory), sharing)
            case .state(let parsed): action = parsed
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }
        do {
            print(try perform(action, directory: directory, sharing: sharing))
            return 0
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    /// Carry out `action` on the state in `directory`, and return what to print. Given the directory of the
    /// shares in `sharing`, it covers those and the owner's browsers too; without it, applications only.
    ///
    /// - Throws: `Failure`, or a state-file error.
    static func perform(_ action: Action, directory: String, sharing: String? = nil, now: Date = Date()) throws -> String {
        switch action {
        case .addClient(let name):
            let made = OAuthClient.machine(named: name, now: now)
            try OAuthClientStore(directory: directory).add(made.client)
            return """
                Machine client "\(name)" (the secret is shown once and cannot be recovered):

                    client_id:     \(made.client.clientID)
                    client_secret: \(made.secret)

                It gets access tokens with grant_type=client_credentials at \(OAuthMetadata.tokenPath),
                sending the secret by client_secret_basic or client_secret_post.
                """
        case .listClients:
            let clients = try OAuthClientStore(directory: directory).all()
            guard !clients.isEmpty else { return "No clients." }
            let formatter = ISO8601DateFormatter()
            return clients.map { client in
                let grants = client.grantTypes.map(\.rawValue).joined(separator: ",")
                return "\(client.clientID)  \(client.name)  \(client.registration.rawValue)  \(grants)  "
                    + formatter.string(from: client.createdAt)
            }.joined(separator: "\n")
        case .removeClient(let id):
            guard try OAuthClientStore(directory: directory).remove(id: id) else { throw Failure.noSuchClient(id) }
            let grants = try OAuthGrantStore(directory: directory)
            for grant in grants.all() where grant.clientID == id { try grants.revoke(grantID: grant.grantID) }
            return "Removed client \(id). Its access tokens stop working."
        case .listGrants:
            let access = try AppAccessStore(directory: directory)
            let list = listing(try OAuthGrantStore(directory: directory).all(), rules: access.rules(for:))
            let browsers = try (sharing.map(AuthSharing.browsers(in:)) ?? []).map { "\n" + OwnerSignInText.line($0) }.joined()
            return (access.isStarted ? list : list + "\n" + rulesNotApplied) + browsers
        case .setAccess(let grantID, let level):
            guard try OAuthGrantStore(directory: directory).all().contains(where: { $0.grantID == grantID }) else {
                throw Failure.noSuchGrant(grantID)
            }
            let store = try AppAccessStore(directory: directory)
            var access = store.access(of: grantID) ?? AppAccess(rules: .lookOnly)
            access.rules.level = level
            try store.set(access, for: grantID)
            return "Grant \(grantID): \(MenuBarText.level(level)). " + (store.isStarted
                ? "It applies to the application's next action."
                : rulesNotApplied)
        case .revoke(nil):
            // Sharing first, and the grants whatever becomes of it.
            let ended = Result { try sharing.map(AuthSharing.endEverything(in:)) }
            let revoked = try OAuthGrantStore(directory: directory).revoke(grantID: nil)
            let grants = revoked.isEmpty ? "No grants to revoke." : revokedText(revoked)
            return try grants + (ended.get().map { "\n" + $0 } ?? "")
        case .revoke(let grantID):
            if let grantID, let sharing, let browser = UUID(uuidString: grantID), try AuthSharing.signOut(browser, in: sharing) {
                return "Signed out browser \(grantID)."
            }
            let revoked = try OAuthGrantStore(directory: directory).revoke(grantID: grantID)
            if let grantID, revoked.isEmpty { throw Failure.noSuchGrant(grantID) }
            return revokedText(revoked)
        }
    }

    private static func revokedText(_ revoked: [String]) -> String {
        "Revoked \(revoked.count == 1 ? "grant \(revoked[0])" : "\(revoked.count) grants"). "
            + "A running serve closes their viewer sessions within a second."
    }

    static let rulesNotApplied = "No serve that knows these rules has run yet: until one does, every application may do everything."

    /// The grants as one line each: id, client, resource, created, last used, ends, what it may do.
    static func listing(_ grants: [OAuthGrant], rules: (String) -> CallerRules) -> String {
        guard !grants.isEmpty else { return "No grants." }
        let formatter = ISO8601DateFormatter()
        return grants.map { grant in
            [grant.grantID, grant.clientID, grant.resource, "created " + formatter.string(from: grant.createdAt),
             "used " + formatter.string(from: grant.lastUsedAt),
             "ends " + formatter.string(from: grant.endsAt),
             "may do: " + MenuBarText.level(rules(grant.grantID).level).lowercased()]
                .joined(separator: "  ")
        }.joined(separator: "\n")
    }

    private static var levelWords: String { accessLevels.map(\.word).joined(separator: " or ") }

    private static var missingCommand: CLIArgumentError {
        .missingArgument("a command: \(approveVerb), list, access, revoke or client", command: commandName)
    }

    private static func parseClient(_ args: [String]) throws -> Action {
        guard let verb = args.first else {
            throw CLIArgumentError.missingArgument("add, list or remove after client", command: commandName)
        }
        let rest = Array(args.dropFirst())
        if let option = rest.first(where: { $0.hasPrefix("-") }) {
            throw CLIArguments.unrecognized(option, command: commandName)
        }
        switch verb {
        case "add":
            guard let name = rest.first else {
                throw CLIArgumentError.missingArgument("a client name", command: commandName)
            }
            guard rest.count == 1 else { throw CLIArguments.unrecognized(rest[1], command: commandName) }
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.count <= maxClientNameLength,
                  !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                throw CLIArgumentError.invalidValue(
                    flag: "client add", value: name,
                    expected: "a name of 1 to \(maxClientNameLength) printable characters")
            }
            return .addClient(name: trimmed)
        case "list":
            if let stray = rest.first { throw CLIArguments.unrecognized(stray, command: commandName) }
            return .listClients
        case "remove":
            guard let id = rest.first else {
                throw CLIArgumentError.missingArgument("a client id", command: commandName)
            }
            guard rest.count == 1 else { throw CLIArguments.unrecognized(rest[1], command: commandName) }
            return .removeClient(id: id)
        default:
            throw CLIArguments.unrecognized(verb, command: commandName)
        }
    }
}
