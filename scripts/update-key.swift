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
// ABOUTME: The key that signs the menu bar app's updates: made once on the maintainer's Mac, used by the release workflow.
// ABOUTME: Usage: swift scripts/update-key.swift create | sign <file>; sign reads the key from UPDATE_SIGNING_KEY.

import CryptoKit
import Foundation
import Security

/// Where the key goes, and where its public half is built into the app.
enum Place {
    static let keychainService = "mirroir update signing"
    static let secretName = "UPDATE_SIGNING_KEY"
    static let repository = "jfarcand/mirroir-mcp"
    static let publicKeySource = "Sources/mirroir-mcp/AppUpdateKey.swift"
    static let signatureSuffix = ".sig"
}

struct Problem: Error { let text: String }

/// The keychain's status for the key: `errSecSuccess` when it holds one.
func keychainStatus() -> OSStatus {
    let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Place.keychainService]
    return SecItemCopyMatching(query as CFDictionary, nil)
}

/// Make the key, keep it in the login keychain, and give it to the release workflow. It is never printed:
/// GitHub does not show a secret again, so the keychain holds the only copy that can be read.
func create() throws {
    guard keychainStatus() == errSecItemNotFound else {
        throw Problem(text: "The keychain already holds “\(Place.keychainService)”. An app in use trusts only that key, "
            + "so it is not replaced.")
    }
    let key = Curve25519.Signing.PrivateKey()
    let secret = Data(key.rawRepresentation.base64EncodedString().utf8)
    let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Place.keychainService,
                                 kSecAttrAccount: Place.repository, kSecValueData: secret]
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else {
        throw Problem(text: "The keychain refused the key: \(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")")
    }
    let github = Process()
    github.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    // Read from standard input: an argument would show in the process list.
    github.arguments = ["gh", "secret", "set", Place.secretName, "--repo", Place.repository]
    let input = Pipe()
    github.standardInput = input
    try github.run()
    try input.fileHandleForWriting.write(contentsOf: secret)
    try input.fileHandleForWriting.close()
    github.waitUntilExit()
    guard github.terminationStatus == 0 else {
        throw Problem(text: "The key is in the keychain, but GitHub did not take it. Sign in with `gh auth login`, then run:\n"
            + "security find-generic-password -s '\(Place.keychainService)' -w | gh secret set \(Place.secretName) "
            + "--repo \(Place.repository)")
    }
    print("The key is in your login keychain as “\(Place.keychainService)” and in GitHub as \(Place.secretName).")
    print("Public key: \(key.publicKey.rawRepresentation.base64EncodedString())")
}

/// Write the signature of the file at `path` beside it. Refuses a key the app does not trust: every
/// installed app would refuse that update.
func sign(_ path: String) throws {
    guard let text = ProcessInfo.processInfo.environment[Place.secretName],
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        throw Problem(text: "\(Place.secretName) is not set to a base64 key.")
    }
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    let trusted = try String(contentsOfFile: Place.publicKeySource, encoding: .utf8)
    guard trusted.contains("\"\(key.publicKey.rawRepresentation.base64EncodedString())\"") else {
        throw Problem(text: "\(Place.secretName) is not the key \(Place.publicKeySource) trusts.")
    }
    let signature = try key.signature(for: Data(contentsOf: URL(fileURLWithPath: path)))
    try Data(signature.base64EncodedString().utf8).write(to: URL(fileURLWithPath: path + Place.signatureSuffix))
    print("Signed \(path)")
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch (arguments.first, arguments.count) {
    case ("create", 1): try create()
    case ("sign", 2): try sign(arguments[1])
    default: throw Problem(text: "Usage: swift scripts/update-key.swift create | sign <file>")
    }
} catch {
    FileHandle.standardError.write(Data("Error: \((error as? Problem)?.text ?? error.localizedDescription)\n".utf8))
    exit(1)
}
