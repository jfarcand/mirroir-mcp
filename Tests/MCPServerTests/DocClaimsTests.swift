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
// ABOUTME: Ties what the docs and website claim to code facts: the tool count, the tools reference table, the MIRROIR_* variables.
// ABOUTME: Reads the repository's own files; a renamed tool or a dropped variable fails here instead of drifting.

import Foundation
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class DocClaimsTests: XCTestCase {

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func read(_ relative: String) -> String {
        (try? String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)) ?? ""
    }

    /// Repository files under `directory` with one of `extensions`, as relative paths.
    private static func files(under directory: String, extensions: Set<String>) -> [String] {
        let base = root.appendingPathComponent(directory)
        guard let walker = FileManager.default.enumerator(atPath: base.path) else { return [] }
        return walker.compactMap { $0 as? String }
            .filter { extensions.contains(($0 as NSString).pathExtension) && !$0.contains("node_modules") }
            .map { "\(directory)/\($0)" }
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).map { match in
            (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }

    /// Pages a reader sees: the README, llms.txt, docs/ and the website.
    private static var publicPages: [String] {
        ["README.md", "llms.txt"] + files(under: "docs", extensions: ["md"])
            + files(under: "website/src", extensions: ["astro", "md", "mdx"])
    }

    /// A count on a line about the read-only allow-list counts that list;
    /// every other count is the whole tool set.
    func testEveryToolCountMatchesTheRegisteredTools() {
        let count = OperatingManualTests.registeredCatalog().count
        XCTAssertGreaterThan(count, 30)
        var claims = 0
        for page in Self.publicPages {
            for line in Self.read(page).components(separatedBy: "\n") {
                let expected = line.contains("readonlyTools") ? PermissionPolicy.readonlyTools.count : count
                // "45 tools", "45 MCP tools", and a heading's "Tools (45 total)".
                let pattern = #"(?i)\b(\d+) (?:MCP )?tools\b|\btools \((\d+) total\)"#
                for match in Self.matches(pattern, in: line) {
                    claims += 1
                    let claimed = match[1].isEmpty ? match[2] : match[1]
                    XCTAssertEqual(Int(claimed), expected, "\(page) claims \(match[0])")
                }
            }
        }
        XCTAssertGreaterThan(claims, 3, "the scan must find the README and site claims")
    }

    func testTheToolsReferenceListsExactlyTheRegisteredTools() {
        let reference = Self.read("docs/tools.md")
        let toolList = reference.components(separatedBy: "\n## ").first { $0.hasPrefix("Tool List") } ?? ""
        let table = Self.matches(#"(?m)^\| `([a-z_]+)` \|"#, in: toolList).map { $0[1] }
        XCTAssertEqual(Set(table).count, table.count, "a tool listed twice")
        XCTAssertEqual(Set(table), Set(OperatingManualTests.registeredCatalog().keys))
    }

    /// The tool grid on mirroir.dev/docs names every registered tool once.
    func testTheWebsiteToolGridListsExactlyTheRegisteredTools() {
        let page = Self.read("website/src/pages/docs.astro")
        let grid = page.components(separatedBy: #"<div class="tool-grid">"#).dropFirst().first ?? ""
        let section = grid.components(separatedBy: "</section>").first ?? ""
        let listed = Self.matches(#"<li><code>([a-z_]+)</code>"#, in: section).map { $0[1] }
        XCTAssertEqual(Set(listed).count, listed.count, "a tool listed twice")
        XCTAssertEqual(Set(listed), Set(OperatingManualTests.registeredCatalog().keys))
    }

    /// Every `MIRROIR_*` variable some code reads: literal names in the Swift
    /// and Rust sources, and the names EnvConfig derives from its settings keys.
    private static var variablesInCode: Set<String> {
        let sources = files(under: "Sources", extensions: ["swift"]) + files(under: "crates/mirroir-run/src", extensions: ["rs"])
            + files(under: "npm", extensions: ["js"]) + ["Package.swift", "mirroir.sh", "get-mirroir.sh"]
        var names: Set<String> = []
        for file in sources {
            let text = read(file)
            names.formUnion(matches(#"MIRROIR_[A-Z0-9_]*[A-Z0-9]"#, in: text).map { $0[0] })
            for key in matches(#"read[A-Za-z0-9]*\(\s*"([a-zA-Z0-9]+)""#, in: text).map({ $0[1] }) {
                names.insert(EnvConfig.envVarName(key))
            }
        }
        return names
    }

    func testEveryDocumentedVariableIsReadByCode() {
        let known = Self.variablesInCode
        XCTAssertTrue(known.contains("MIRROIR_OMIT_SCREENSHOT"), "the scan must see EnvConfig")
        for page in Self.publicPages {
            for name in Set(Self.matches(#"MIRROIR_[A-Z0-9_]*[A-Z0-9]"#, in: Self.read(page)).map({ $0[0] })) {
                XCTAssertTrue(known.contains(name), "\(page) names \(name), which no code reads")
            }
        }
    }
}
