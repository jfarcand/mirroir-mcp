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
// ABOUTME: Loads the relay tunnel's golden fixtures from Tests/Fixtures/relay-tunnel for the codec and state-machine tests.
// ABOUTME: A case is a `.hex` file and a `.json` file of the same name; a file without its pair is an error.

import Foundation
import XCTest

/// One golden case: its bytes and its decoded description.
struct RelayFixtureCase {
    /// Path under the fixture root without extension, e.g. `frames/valid/ping`.
    let name: String
    let bytes: [UInt8]
    let json: [String: Any]

    func string(_ key: String) -> String? { json[key] as? String }
    func int(_ key: String) -> Int? { (json[key] as? NSNumber)?.intValue }
    func bool(_ key: String) -> Bool? { json[key] as? Bool }
}

enum RelayFixtures {

    struct LoadError: Error, CustomStringConvertible {
        let description: String
    }

    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/relay-tunnel")

    /// The directories that hold cases, relative to the root.
    static let directories = ["frames/valid", "frames/invalid", "signature", "proxy-v2"]

    /// Bytes from lowercase hexadecimal; nil for anything else.
    static func bytes(hex: String) -> [UInt8]? {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[index...index + 1], as: UTF8.self), radix: 16) else {
                return nil
            }
            bytes.append(byte)
        }
        return bytes
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Every case of `directory`, sorted by name.
    static func cases(in directory: String) throws -> [RelayFixtureCase] {
        let base = root.appendingPathComponent(directory)
        let files = try FileManager.default.contentsOfDirectory(atPath: base.path)
        let names = Set(files.map { ($0 as NSString).deletingPathExtension })
        return try names.sorted().map { try load("\(directory)/\($0)") }
    }

    /// The case named `name`, e.g. `frames/valid/open-ipv4`.
    static func load(_ name: String) throws -> RelayFixtureCase {
        let hexURL = root.appendingPathComponent(name + ".hex")
        let jsonURL = root.appendingPathComponent(name + ".json")
        guard let text = try? String(contentsOf: hexURL, encoding: .utf8),
              let jsonData = try? Data(contentsOf: jsonURL) else {
            throw LoadError(description: "\(name): a case needs both a .hex and a .json file")
        }
        guard text.hasSuffix("\n"), let bytes = bytes(hex: String(text.dropLast())) else {
            throw LoadError(description: "\(name).hex is not one line of lowercase hexadecimal")
        }
        guard let json = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw LoadError(description: "\(name).json is not an object")
        }
        return RelayFixtureCase(name: name, bytes: bytes, json: json)
    }

    /// Every file under the root, as paths relative to it.
    static func allFiles() -> [String] {
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { return [] }
        return walker.compactMap { $0 as? String }.filter { path in
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isDirectory)
            return !isDirectory.boolValue
        }.sorted()
    }

    /// An address as text: dotted for 4 bytes, RFC 5952 for 16.
    static func addressText(_ bytes: [UInt8]) -> String? {
        let family = bytes.count == 4 ? AF_INET : AF_INET6
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(family, bytes, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        return String(cString: buffer)
    }
}
