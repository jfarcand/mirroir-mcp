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
// ABOUTME: The key two app names are compared by: format marks dropped, case and accents folded, letters and digits only.
// ABOUTME: As coarse as every launcher matcher, so blockedApps and allowedApps hold whatever spelling opens the app.

import Foundation

/// Compares app names the way the launchers can match them. A name that
/// differs from a listed one only by case, accents, spaces, punctuation or
/// the invisible marks Spotlight wraps names in is the same app: the launcher
/// would open it, so the permission check must treat it as listed.
public enum AppNameKey {

    /// The comparison key of `name`.
    public static func key(_ name: String) -> String {
        let visible = name.unicodeScalars.filter { $0.properties.generalCategory != .format }
        let folded = String(String.UnicodeScalarView(visible))
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// Whether `names` lists `name` under its key.
    public static func contains(_ names: [String], _ name: String) -> Bool {
        let wanted = key(name)
        return names.contains { key($0) == wanted }
    }
}
