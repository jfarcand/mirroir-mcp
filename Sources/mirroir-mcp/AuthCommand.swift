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
// ABOUTME: CLI command `mirroir-mcp auth`: the owner key, the grants applications hold (list, revoke), and machine clients.
// ABOUTME: Secrets are printed once and only their hashes are stored, under the OAuth state directory.

import Darwin
import Foundation

/// `mirroir-mcp auth owner-key [--rotate]`, `auth list`, `auth revoke <grant-id>|--all`
/// and `mirroir-mcp auth client add|list|remove`.
enum AuthCommand {

    /// The word after `mirroir-mcp`.
    static let commandName = "auth"
    /// Replaces an existing owner key.
    static let rotateOption = "--rotate"
    /// Revokes every grant.
    static let allOption = "--all"
    /// Longest client name accepted, in characters.
    static let maxClientNameLength = 200

    /// What a command line asks for.
    enum Action: Equatable {
        case ownerKey(rotate: Bool)
        case addClient(name: String)
        case listClients
        case removeClient(id: String)
        case listGrants
        /// Revoke one grant, or every grant when `grantID` is nil.
        case revoke(grantID: String?)
    }

    /// Why an accepted command line could not be carried out.
    enum Failure: LocalizedError, Equatable {
        case ownerKeyExists
        case noSuchClient(String)
        case noSuchGrant(String)

        var errorDescription: String? {
            switch self {
            case .noSuchGrant(let id):
                return "No grant \(id). `mirroir-mcp auth list` shows the grants."
            case .ownerKeyExists:
                return "An owner key already exists. `mirroir-mcp auth owner-key \(rotateOption)` replaces it."
            case .noSuchClient(let id):
                return "No client \(id). `mirroir-mcp auth client list` shows the clients."
            }
        }
    }

    static var usage: String {
        """
        Usage: mirroir-mcp auth <command>

        Manages who may use serve's public mode (OAuth 2.1).

          owner-key [\(rotateOption)]  Make the owner key and print it once. Type it on the
                                authorize page to approve an application. \(rotateOption) replaces
                                an existing key; grants made with the old one stay valid.
          list                  List the grants: which application may use the phone, for
                                what, since when, last used, and until when at most.
          revoke <grant-id>     Withdraw one grant: its tokens stop working and its open
                                viewer sessions close. The application must ask again.
          revoke \(allOption)          Withdraw every grant. With a new owner key, this locks
                                everyone out. Machine clients keep working until removed.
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
    static func parseArguments(_ args: [String]) throws -> Action {
        guard let first = args.first else { throw missingCommand }
        switch first {
        case "owner-key":
            let rest = Array(args.dropFirst())
            try CLIArguments.requireOnly([rotateOption], in: rest, command: commandName)
            guard rest.count <= 1 else { throw CLIArguments.unrecognized(rest[1], command: commandName) }
            return .ownerKey(rotate: rest == [rotateOption])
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
        case rotateOption, allOption:
            throw missingCommand
        default:
            throw CLIArguments.unrecognized(first, command: commandName)
        }
    }

    /// Run `auth`. Returns 0, 1 when the action failed, or the usage exit code.
    static func run(arguments: [String], directory: String = OAuthStateFile.defaultDirectory) -> Int32 {
        let action: Action
        do {
            action = try parseArguments(arguments)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }
        do {
            print(try perform(action, directory: directory))
            return 0
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    /// Carry out `action` on the state in `directory`, and return what to print.
    ///
    /// - Throws: `Failure`, or a state-file error.
    static func perform(_ action: Action, directory: String, now: Date = Date()) throws -> String {
        switch action {
        case .ownerKey(let rotate):
            if OwnerKey.exists(in: directory), !rotate { throw Failure.ownerKeyExists }
            let key = OwnerKey.generate()
            try OwnerKey.store(key, in: directory)
            return """
                Owner key (shown once; keep it in your password manager):

                    \(key)

                Type it on the authorize page when an application asks to use this Mac's iPhone.
                """ + (rotate ? "\nThe old key no longer works. Existing grants stay valid." : "")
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
            return "Removed client \(id). Its access tokens stop working."
        case .listGrants:
            return listing(try OAuthGrantStore(directory: directory).all())
        case .revoke(let grantID):
            let revoked = try OAuthGrantStore(directory: directory).revoke(grantID: grantID)
            if let grantID, revoked.isEmpty { throw Failure.noSuchGrant(grantID) }
            guard !revoked.isEmpty else { return "No grants to revoke." }
            return "Revoked \(revoked.count == 1 ? "grant \(revoked[0])" : "\(revoked.count) grants"). "
                + "A running serve closes their viewer sessions within a second."
        }
    }

    /// The grants as one line each: id, client, resource, created, last used, ends.
    static func listing(_ grants: [OAuthGrant]) -> String {
        guard !grants.isEmpty else { return "No grants." }
        let formatter = ISO8601DateFormatter()
        return grants.map { grant in
            [grant.grantID, grant.clientID, grant.resource, "created " + formatter.string(from: grant.createdAt),
             "used " + formatter.string(from: grant.lastUsedAt),
             "ends " + formatter.string(from: min(grant.refreshExpiresAt, grant.familyExpiresAt))]
                .joined(separator: "  ")
        }.joined(separator: "\n")
    }

    private static var missingCommand: CLIArgumentError {
        .missingArgument("a command: owner-key, list, revoke or client", command: commandName)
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
