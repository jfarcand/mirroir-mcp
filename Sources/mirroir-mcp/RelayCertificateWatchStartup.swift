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
// ABOUTME: Wires the certificate watch into `serve --relay`: an open alarm keeps the tunnel down from the start, and a new
// ABOUTME: one notifies the person at the Mac and closes the tunnel for good. Loopback and public mode keep serving.

import Foundation
import HelperLib
import os

/// The certificate watch's place in serve's start.
enum RelayCertificateWatchStartup {

    /// The watcher, held until the process exits.
    private static let held = OSAllocatedUnfairLock<CertificateWatcher?>(initialState: nil)

    /// The tunnel to close when an alarm is raised; nil while it is held off.
    private static let tunnel = OSAllocatedUnfairLock<RelayServe?>(initialState: nil)

    /// Whether an alarm the owner has not answered keeps the tunnel down. When it does, the
    /// person at the Mac is told, and the tunnel's state says why.
    static func alarmHoldsTunnelOff(hostname: String, directory: String = RelayEnrolmentStore.defaultDirectory,
                                    notifier: any UserNotifying = OsascriptNotifier()) -> Bool {
        let state = CertificateWatchState.load(hostname: hostname, from: directory)
        guard state.holdsTunnelOff else { return false }
        let line = CertificateWatchReport.tunnelLine(hostname: hostname)
        RelayServe.recordHeldOff(line: line, in: directory)
        fputs("Relay: \(line)\n", stderr)
        let notice = CertificateWatchReport.notification(state.openAlarms, hostname: hostname)
        notifier.notify(title: notice.title, message: notice.message)
        return true
    }

    /// Start watching the public logs for `hostname`. A new alarm closes `running`, the tunnel serve holds.
    static func watch(hostname: String, running: RelayServe?, certificatePath: String,
                      notifier: any UserNotifying = OsascriptNotifier()) {
        tunnel.withLock { $0 = running }
        let paths = CertificateWatcher.Paths(relayDirectory: RelayEnrolmentStore.defaultDirectory,
                                             acmeDirectory: ACMEStore.defaultDirectory,
                                             certificatePath: certificatePath)
        let watcher = CertificateWatcher(
            hostname: hostname, fetcher: CertSpotterClient(apiKey: EnvConfig.certSpotterAPIKey), paths: paths,
            onAlarm: { alarms in
                let running = tunnel.withLock { current -> RelayServe? in
                    defer { current = nil }
                    return current
                }
                raise(alarms, hostname: hostname, tunnel: running, notifier: notifier)
            })
        held.withLock { $0 = watcher }
        watcher.start()
    }

    /// Close `running` for good, record why where `relay status` and doctor read it, then tell the
    /// person at the Mac. The tunnel goes first: the notification can take seconds to show.
    static func raise(_ alarms: [CertificateAlarm], hostname: String, tunnel running: RelayServe?,
                      directory: String = RelayEnrolmentStore.defaultDirectory, notifier: any UserNotifying) {
        let line = CertificateWatchReport.tunnelLine(hostname: hostname)
        running?.halt(line: line)
        // Whichever way the tunnel ended, and when none was running, the alarm is the reason on disk.
        RelayServe.recordHeldOff(line: line, in: directory)
        let notice = CertificateWatchReport.notification(alarms, hostname: hostname)
        notifier.notify(title: notice.title, message: notice.message)
    }
}
