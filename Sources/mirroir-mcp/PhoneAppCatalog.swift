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
// ABOUTME: The iPhone apps this Mac knows, with each one's name in every language, read from the Launch Services database.
// ABOUTME: Serves the Permissions list: what to suggest while typing, and every name an app the owner picks goes by.

import Foundation
import HelperLib

/// One iPhone app, as macOS registered it for iPhone Mirroring.
struct PhoneApp: Equatable, Sendable, Identifiable {
    /// Its bundle identifier.
    let id: String
    /// Its names in the owner's languages, in their order; its default name when it has none of them.
    let ownNames: [String]
    /// Every name it goes by, `ownNames` first, without two that read the same.
    let names: [String]
    /// The comparison keys of `names`, in their order. Kept, because making one is slow and a list is
    /// searched at each letter typed.
    let keys: [String]
    /// For each of `ownNames`, the keys of the name and of each of its words.
    private let starts: [[String]]

    init(id: String, ownNames: [String], names: [String]) {
        self.id = id
        self.ownNames = ownNames
        self.names = names
        keys = names.map(AppNameKey.key)
        starts = ownNames.map { name in [AppNameKey.key(name)] + name.split(separator: " ").map { AppNameKey.key(String($0)) } }
    }

    var name: String { ownNames.first ?? id }

    /// The name to offer this app under when `key` is typed: one in the owner's languages that starts with
    /// it, or has a word that does, then one in any language that is the whole of it.
    func label(for key: String) -> String? {
        if let own = starts.firstIndex(where: { $0.contains { $0.hasPrefix(key) } }) { return ownNames[own] }
        return keys.firstIndex(of: key).map { names[$0] }
    }
}

/// Reads the iPhone apps macOS keeps placeholders of. It may lack an app; the owner then types its name.
enum PhoneAppCatalog {

    /// An app to offer for what was typed.
    struct Suggestion: Equatable, Identifiable {
        let app: PhoneApp
        /// The name that matched: the app's name in another language when that is what was typed.
        let label: String
        var id: String { app.id }
    }

    private static let tool = "/System/Library/Frameworks/CoreServices.framework/Frameworks/"
        + "LaunchServices.framework/Support/lsregister"
    private static let placeholderClass = "kLSBundleClassRemotePlaceholder"
    /// The key of the name used when no language matches.
    private static let defaultLanguage = "LSDefaultLocalizedValue"

    /// The apps macOS knows now. It takes about two seconds: not for the main thread.
    static func load(languages: [String] = Locale.preferredLanguages) -> [PhoneApp] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["-dump", "Bundle"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            DebugLog.persist("menu", "the iPhone's apps could not be read: \(error.localizedDescription)")
            return []
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let apps = parse(String(decoding: data, as: UTF8.self), languages: languages)
        DebugLog.persist("menu", "macOS knows \(apps.count) iPhone apps")
        return apps
    }

    /// The iPhone apps in a dump of the database: one record a bundle, between lines of dashes.
    static func parse(_ dump: String, languages: [String]) -> [PhoneApp] {
        var found: [String: PhoneApp] = [:]
        var fields: [Substring: Substring] = [:]
        func endRecord() {
            if let app = app(from: fields, languages: languages) { found[app.id] = app }
            fields = [:]
        }
        for line in dump.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("----------") {
                endRecord()
            } else if line.first?.isLetter == true, let colon = line.firstIndex(of: ":") {
                fields[line[..<colon]] = line[line.index(after: colon)...].drop { $0 == " " }
            }
        }
        endRecord()
        return found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func app(from fields: [Substring: Substring], languages: [String]) -> PhoneApp? {
        guard fields["class"]?.hasPrefix(placeholderClass) == true,
              let id = fields["identifier"].map({ String($0).trimmingCharacters(in: .whitespaces) }), !id.isEmpty else { return nil }
        let translated = translations(fields["localizedNames"] ?? "")
        // "fr-CA" is written "fr_CA" there, and falls back to "fr".
        let wanted = languages.flatMap { [$0.replacingOccurrences(of: "-", with: "_"), String($0.prefix { $0 != "-" })] }
        let own = distinct(wanted.compactMap { translated[$0] })
        let names = distinct(own + [translated[defaultLanguage], fields["displayName"].map(String.init), fields["name"].map(String.init)]
            .compactMap { $0 } + translated.sorted { $0.key < $1.key }.map(\.value))
        guard let first = names.first else { return nil }
        return PhoneApp(id: id, ownNames: own.isEmpty ? [first] : own, names: names)
    }

    /// `names` as they are read, without the empty ones and the repeats.
    private static func distinct(_ names: [String]) -> [String] {
        var keys: Set<String> = []
        return names.map(visible).filter { !$0.isEmpty && keys.insert(AppNameKey.key($0)).inserted }
    }

    /// `"fr" = "Calculatrice", "en" = ?, …` by language; a language without a name is left out.
    private static func translations(_ field: Substring) -> [String: String] {
        var result: [String: String] = [:]
        for match in String(field).matches(of: /"([^"]+)" = "([^"]*)"/) { result[String(match.1)] = String(match.2) }
        return result
    }

    /// `name` without the invisible marks some apps write in theirs.
    private static func visible(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .trimmingCharacters(in: .whitespaces)
    }

    /// The apps whose name in one of the owner's languages, or a word of it, starts with `typed`, and those
    /// that go by the whole of it in any language; every app while nothing is typed.
    static func suggestions(_ typed: String, among apps: [PhoneApp]) -> [Suggestion] {
        let key = AppNameKey.key(typed)
        guard !key.isEmpty else { return apps.map { Suggestion(app: $0, label: $0.name) } }
        return apps.compactMap { app in app.label(for: key).map { Suggestion(app: app, label: $0) } }
    }

    /// The app that goes by `name`: the one that shows it to the owner first, then the only one that has it in some language.
    static func app(named name: String, among apps: [PhoneApp]) -> PhoneApp? {
        let key = AppNameKey.key(name)
        if let shown = apps.first(where: { AppNameKey.key($0.name) == key }) { return shown }
        let others = apps.filter { $0.keys.contains(key) }
        return others.count == 1 ? others.first : nil
    }

    /// `listed` with every name of each app macOS knows, so an app the owner typed is closed in every language.
    static func completing(_ listed: [CallerRules.ListedApp], among apps: [PhoneApp]) -> [CallerRules.ListedApp] {
        listed.map { entry in
            guard entry.otherNames.isEmpty, let app = app(named: entry.name, among: apps) else { return entry }
            return .init(entry.name, opens: entry.opens, otherNames: app.names)
        }
    }
}
