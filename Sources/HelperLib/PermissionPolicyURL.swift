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
// ABOUTME: Whether open_url may open a URL: while apps are restricted, only web pages, since a deep link opens an app.
// ABOUTME: A deep link names no app the way blockedApps and driving.allowedApps do, so it cannot be checked against them.

import Foundation

extension PermissionPolicy {

    /// The URL schemes Safari opens as pages, staying in Safari.
    public static let webSchemes: Set<String> = ["http", "https"]

    /// Whether `url` may be opened. Without `blockedApps` or driving mode any
    /// URL may. With either, only a web page: any other scheme is a deep link
    /// that hands the phone to an app, which cannot be named here to check.
    public func checkURLOpen(_ url: String) -> PermissionDecision {
        let restricted = !(config?.blockedApps ?? []).isEmpty || driving != nil
        guard restricted,
              let scheme = URLComponents(string: url.trimmingCharacters(in: .whitespaces))?.scheme?.lowercased(),
              !Self.webSchemes.contains(scheme) else { return .allowed }
        return .denied(reason:
            "'\(url)' is a link that opens an app, not a web page. While blockedApps or driving mode is set, "
            + "open_url opens only http and https URLs: the app a link opens cannot be checked against those "
            + "lists. Open the app with launch_app instead. " + AgentInstruction.userDecides)
    }
}
