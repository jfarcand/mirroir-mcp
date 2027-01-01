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
// ABOUTME: What the menu bar app reads and changes on this Mac: enrolment, agent, alarms, pause, grants and login item.
// ABOUTME: Closures over the same stores the CLI commands use, so tests pass their own and touch nothing real.

import AppKit
import Foundation
import HelperLib

/// The menu bar app's system: every fact it reads and every change it makes outside `RelayConsole`.
struct MenuBarSystem: Sendable {
    var console: RelayConsole.Dependencies
    var enrolment: @Sendable () -> RelayEnrolment?
    var alarms: @Sendable (_ hostname: String) -> [CertificateAlarm]
    var isPaused: @Sendable () -> Bool
    var setPaused: @Sendable (Bool) throws -> Void
    /// Turn the relay on or off. Slow: it installs and starts the agent.
    var setRelay: @Sendable (_ on: Bool, _ hostname: String) throws -> Void
    /// The apps with access, and what the owner lets each do. Throws when their files cannot be read.
    var apps: @Sendable () throws -> [ConnectedApp]
    var setAccess: @Sendable (_ access: AppAccess, _ grantID: String) throws -> Void
    var revokeEveryApp: @Sendable () throws -> Void
    /// Accept the alarms' certificates as this Mac's.
    var trust: @Sendable ([CertificateAlarm]) throws -> Void
    var viewerOn: @Sendable () -> Bool
    /// The viewer page's address, with a link that works once.
    var viewerLink: @Sendable () -> String
    var opensAtLogin: @Sendable () -> Bool
    var setOpensAtLogin: @Sendable (Bool) throws -> Void
    /// The version of the background agent's bundle; nil when there is none.
    var agentVersion: @Sendable () -> String?
    /// Whether a background agent is installed, with the relay or without.
    var hasAgent: @Sendable () -> Bool
    /// Install and start the agent for this Mac's own apps, keeping the options of one that is there. Slow.
    var installAgent: @Sendable () throws -> Void
    /// What the apps of this Mac may do with the iPhone.
    var localAccess: @Sendable () -> LocalAccess
    /// Change it, and restart the agent, which reads it when it starts. Slow.
    var setLocalAccess: @Sendable (LocalAccess) throws -> Void
    /// The iPhone apps every app is held to, and how to change the rule of one.
    var phoneAppRules: @Sendable () -> PhoneAppRules
    var setPhoneAppRule: @Sendable (_ app: String, _ rule: PhoneAppRules.Rule) throws -> Void
    /// The apps of this Mac that can use the iPhone. Slow: called off the main thread.
    var localApps: @Sendable () -> [LocalAppStatus]
    var connectLocalApp: @Sendable (LocalApp) throws -> Void
    /// The settings that connect an app this one does not know.
    var localAppSettings: @Sendable () throws -> String
    /// The newest release, when it is newer than this app and the settings let mirroir ask. Slow.
    var newerVersion: @Sendable () -> String?
    /// Ask for the newest release now, because the person wants to know. Slow.
    var checkForUpdate: @Sendable () -> UpdateCheck.Answer
    /// Replace this app and its agent with that release. Slow. See `AppUpdate.install`.
    var installUpdate: @Sendable (_ version: String) throws -> String?
    /// The iPhone apps macOS knows. Slow: called off the main thread.
    var phoneApps: @Sendable () -> [PhoneApp]
    /// Shows iPhone Mirroring and has the agent press its Connect.
    var connectPhone: @Sendable () -> Void
    /// What the relay offers someone who turns it on; nil when it does not say. Slow.
    var relayOffer: @Sendable () -> RelayOffer?
    var notify: @Sendable (_ title: String, _ message: String) -> Void

    /// The real system. `appPath` is the app bundle the login item opens.
    static func live(appPath: String) -> MenuBarSystem {
        let relayDirectory = RelayEnrolmentStore.defaultDirectory
        let oauthDirectory = OAuthStateFile.defaultDirectory
        let paths = InstallAgentPaths.live
        let localApps = LocalApps(command: ServeAppBundle.executablePath(in: appPath, spec: .menuBar))
        // An app writes this path into others' settings, so it must be one that lasts.
        let requireInstalled: @Sendable () throws -> Void = {
            guard MenuBarLoginItem.isInstalled(appPath: appPath) else { throw MenuBarLoginItem.Failure.notInstalled }
        }
        return MenuBarSystem(
            console: .live(),
            enrolment: { try? RelayEnrolmentStore.load(from: relayDirectory) },
            alarms: { CertificateWatchState.load(hostname: $0, from: relayDirectory).openAlarms },
            isPaused: { OwnerPause.current() != nil },
            setPaused: { paused in
                if paused { _ = try OwnerPause.pause(reason: nil) } else { _ = try OwnerPause.resume() }
            },
            setRelay: { on, hostname in
                try RelaySwitch.set(on: on, hostname: hostname, acme: .fromSettings, paths: paths)
            },
            apps: {
                let access = try AppAccessStore(directory: oauthDirectory)
                return ConnectedApp.list(grants: try OAuthGrantStore(directory: oauthDirectory).all(),
                                         clients: try OAuthClientStore(directory: oauthDirectory).all(),
                                         access: access.access(of:))
            },
            setAccess: { try AppAccessStore(directory: oauthDirectory).set($0, for: $1) },
            revokeEveryApp: { _ = try AuthCommand.perform(.revoke(grantID: nil), directory: oauthDirectory) },
            trust: { alarms in
                for alarm in alarms {
                    _ = try RelayTrustCertificate.trust(prefix: alarm.certSHA256, directory: relayDirectory, now: Date())
                }
            },
            viewerOn: { DoctorViewerCheck.isOn(plistPath: paths.plist) },
            viewerLink: { ViewerPage.installed(plistPath: paths.plist).linkOrAddress() },
            opensAtLogin: { MenuBarLoginItem.isOn(appPath: appPath) },
            setOpensAtLogin: { try MenuBarLoginItem.set($0, appPath: appPath) },
            agentVersion: {
                Bundle(path: paths.bundle)?.infoDictionary?["CFBundleShortVersionString"] as? String
            },
            hasAgent: { DoctorViewerCheck.agentArguments(plistPath: paths.plist) != nil },
            installAgent: { try LocalAgent.install(paths: paths) },
            localAccess: { LocalAccess.current() },
            setLocalAccess: { access in
                try access.save()
                try AgentLaunch.start(plist: paths.plist, launchctl: ProcessLaunchctl())
            },
            phoneAppRules: { PhoneAppRules.current() },
            setPhoneAppRule: { try PhoneAppRules.set($0, to: $1) },
            localApps: { localApps.all() },
            connectLocalApp: { app in
                try requireInstalled()
                try localApps.connect(app)
            },
            localAppSettings: {
                try requireInstalled()
                return localApps.settingsToCopy
            },
            newerVersion: {
                guard EnvConfig.updateCheck, let latest = UpdateCheck.liveLatest(policy: .reuse),
                      UpdateCheck.isNewer(latest, than: MirroirVersion.current) else { return nil }
                return latest
            },
            checkForUpdate: { UpdateCheck.liveAnswer() },
            installUpdate: { version in
                try AppUpdate(appPath: appPath) { AppUpdate.agentOptions(plist: paths.plist) }.install(version)
            },
            phoneApps: { PhoneAppCatalog.load() },
            connectPhone: {
                guard let app = NSWorkspace.shared.urlForApplication(
                    withBundleIdentifier: IPhoneMirroringTarget.realMirroringBundleID) else { return }
                NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
                    // The window says what it still needs when this does not connect it.
                    let agent = ApprovalSocketClient(path: ApprovalSocket.path(in: oauthDirectory))
                    let connected = (try? agent.connectPhone()) ?? false
                    DebugLog.persist("menu", "connect the iPhone: \(connected ? "connected" : "not connected")")
                }
            },
            relayOffer: { RelayOfferClient.offer(relayURL: RelayConsoleText.defaultRelayURL) },
            notify: { _ = OsascriptNotifier().notify(title: $0, message: $1) })
    }

    /// Why the pairing made at `enrolledAt` no longer works, by the tunnel's last word; nil while it does.
    static func pairingLoss(_ state: RelayTunnelState?, enrolledAt: Date) -> MenuBarFacts.PairingLoss? {
        guard let state, state.phase == .stopped, state.at >= enrolledAt else { return nil }
        func says(_ reason: RelayReconnectPolicy.StopReason) -> Bool { state.detail.contains(reason.explanation) }
        if says(.deviceRevoked) { return .revoked }
        return says(.authFailed) || says(.keyFailed) ? .keyRefused : nil
    }

    /// The first of the agent's macOS grants that `report` finds off.
    static func missingGrant(in report: RelayAgentHealth.Report) -> RelayConsoleSnapshot.Check? {
        report.checks.first { check in
            check.status == .fail && PermissionGuidance.Pane.allCases.contains { $0.title == check.name }
        }
    }
}

extension ACMECertificateManager.Options {
    /// The ACME options the settings name.
    static var fromSettings: ACMECertificateManager.Options {
        ACMECertificateManager.Options(
            directoryURL: EnvConfig.acmeDirectoryURL,
            contact: EnvConfig.acmeContactEmail.isEmpty ? nil : EnvConfig.acmeContactEmail,
            caFile: EnvConfig.acmeCAFile.isEmpty ? nil : EnvConfig.acmeCAFile)
    }
}
