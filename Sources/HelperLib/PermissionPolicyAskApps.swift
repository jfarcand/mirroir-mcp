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
// ABOUTME: The rule of askApps: an app listed there stays closed until the owner, asked on the Mac, allows it.
// ABOUTME: Unasked it is a refusal like blockedApps, so a check that knows nothing of the question keeps it closed.

import Foundation

extension PermissionPolicy {

    /// The last question of `checkAppLaunch`, asked when no other rule refuses `appName`.
    func checkAskedApp(_ appName: String, in config: PermissionConfig?) -> PermissionDecision {
        guard let listed = Self.askedName(of: appName, in: config), !ownerAllowed(listed) else { return .allowed }
        return .denied(reason:
            "App '\(listed)' is in askApps in \(Self.configPath): it opens only after the owner allows it on "
            + "the Mac. launch_app, or a launch step of run_steps, asks them; nothing else opens it until then. "
            + AgentInstruction.ownerIsAsked)
    }

    /// The app of `askApps` that `appName` is, as the owner spelled it, when
    /// the owner's yes is all it lacks to open. Nil when it may open already,
    /// or when another rule refuses it whatever they answer.
    public func appToAskAbout(_ appName: String) -> String? {
        guard case .denied = checkAppLaunch(appName),
              case .allowed = assumingOwnerAllows().checkAppLaunch(appName) else { return nil }
        return Self.askedName(of: appName, in: fileSource().config)
    }

    /// This policy as it would be with every app of `askApps` allowed.
    public func assumingOwnerAllows() -> PermissionPolicy {
        PermissionPolicy(skipPermissions: skipPermissions, config: config, fileSource: fileSource,
                         drivingSource: drivingSource, ownerAllowed: { _ in true }, callerSource: callerSource,
                         settingsNames: settingsNames)
    }

    private static func askedName(of appName: String, in config: PermissionConfig?) -> String? {
        let wanted = AppNameKey.key(appName)
        return config?.askApps?.first { AppNameKey.key($0) == wanted }
    }
}
