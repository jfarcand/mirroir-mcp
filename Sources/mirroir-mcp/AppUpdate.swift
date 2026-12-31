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
// ABOUTME: Replaces the menu bar app, and the agent it installed, with a newer release: one click in its menu.
// ABOUTME: Nothing downloaded is opened before its signature is checked, and the app stays as it is when a step fails.

import AppKit
import CryptoKit
import Foundation

/// One way to bring the app at `appPath` up to a published release.
struct AppUpdate: Sendable {

    /// Why the app was not replaced. It is as it was in every case.
    enum Failure: LocalizedError, Equatable {
        case notNewer(String)
        case download(String)
        case notOurs
        case wrongContent(String)
        case replace(String)

        var errorDescription: String? {
            let kept = " mirroir was not changed."
            switch self {
            case .notNewer(let version): return "\(version) is not newer than this mirroir." + kept
            case .download(let why): return "The update could not be downloaded: \(why)." + kept
            case .notOurs: return "The update is not signed by mirroir, so it was not opened." + kept
            case .wrongContent(let why): return "The update is not what it should be: \(why)." + kept
            case .replace(let why): return "The app could not be replaced: \(why)." + kept
            }
        }
    }

    static let releasesURL = "https://github.com/jfarcand/mirroir-mcp/releases/download"
    static let imageName = "mirroir.dmg"
    static let signatureSuffix = ".sig"
    static let appName = "mirroir.app"
    private static let downloadTimeoutSeconds: TimeInterval = 600
    private static let toolTimeoutSeconds = 120
    /// hdiutil answers "Resource busy" while another process, often Spotlight, holds the volume.
    private static let imageAttempts = 4
    private static let imageRetrySeconds: TimeInterval = 2

    let appPath: String
    var current = MirroirVersion.current
    var publicKey = AppUpdateKey.publicKey
    var releases = AppUpdate.releasesURL
    /// The options the background agent runs with; nil when there is none.
    var agentOptions: @Sendable () -> [String]?

    init(appPath: String, agentOptions: @escaping @Sendable () -> [String]?) {
        self.appPath = appPath
        self.agentOptions = agentOptions
    }

    /// The options of the agent whose plist is at `plist`.
    static func agentOptions(plist: String) -> [String]? {
        guard let arguments = DoctorViewerCheck.agentArguments(plistPath: plist),
              let command = arguments.firstIndex(of: ServeCommand.commandName) else { return nil }
        return Array(arguments.dropFirst(command + 1))
    }

    /// Put release `version` in place of the app, then have it install its agent over the one that runs.
    ///
    /// - Returns: Why the agent was not updated; nil when it was, or when there is none. The new app offers it again.
    /// - Throws: `Failure`, or `MenuBarLoginItem.Failure.notInstalled` for an app that runs from its disk image.
    func install(_ version: String) throws -> String? {
        guard MenuBarLoginItem.isInstalled(appPath: appPath) else { throw MenuBarLoginItem.Failure.notInstalled }
        guard version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil,
              UpdateCheck.isNewer(version, than: current) else { throw Failure.notNewer(version) }
        let image = try download("\(releases)/v\(version)/\(Self.imageName)")
        let signature = try download("\(releases)/v\(version)/\(Self.imageName)\(Self.signatureSuffix)")
        guard isOurs(image, signature: signature) else { throw Failure.notOurs }

        // Beside the app: replacing it is then one move on one volume, never half a copy.
        let work = URL(fileURLWithPath: appPath).deletingLastPathComponent()
            .appendingPathComponent(".mirroir-update-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let staged = work.appendingPathComponent(Self.appName)
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let file = work.appendingPathComponent(Self.imageName)
            try image.write(to: file)
            try copyApp(from: file, mountedAt: work.appendingPathComponent("image"), to: staged)
            try check(staged, is: version)
            _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: appPath), withItemAt: staged)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.replace(error.localizedDescription)
        }
        return updateAgent()
    }

    // MARK: - The download

    private func download(_ address: String) throws -> Data {
        guard let url = URL(string: address) else { throw Failure.download("\(address) is not an address") }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<Data, Failure> = .failure(.download("no answer"))
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: Self.downloadTimeoutSeconds)
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let error {
                result = .failure(.download(error.localizedDescription))
            } else if let data, status == 200 {
                result = .success(data)
            } else {
                result = .failure(.download("\(url.lastPathComponent) answered HTTP \(status)"))
            }
            done.signal()
        }
        task.resume()
        guard done.wait(timeout: .now() + Self.downloadTimeoutSeconds) == .success else {
            task.cancel()
            throw Failure.download("it took too long")
        }
        return try result.get()
    }

    private func isOurs(_ image: Data, signature text: Data) -> Bool {
        let base64 = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let signature = Data(base64Encoded: base64), let raw = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: image)
    }

    // MARK: - The app inside

    private func copyApp(from image: URL, mountedAt mount: URL, to staged: URL) throws {
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        let attach = ["attach", image.path, "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path]
        try hdiutil(attach)
        do {
            try FileManager.default.copyItem(at: mount.appendingPathComponent(Self.appName), to: staged)
        } catch {
            try? hdiutil(["detach", mount.path, "-force"])
            throw Failure.wrongContent(error.localizedDescription)
        }
        // Removing the work folder while the image is mounted inside it would fail, and leave both.
        try hdiutil(["detach", mount.path, "-force"])
    }

    private func hdiutil(_ arguments: [String]) throws {
        var problem = ""
        for attempt in 1...Self.imageAttempts {
            guard let failure = run("/usr/bin/hdiutil", arguments) else { return }
            problem = failure
            if attempt < Self.imageAttempts { Thread.sleep(forTimeInterval: Self.imageRetrySeconds) }
        }
        throw Failure.wrongContent(problem)
    }

    /// The signature names our key, not a release: an older one, signed as well, must not pass for `version`.
    private func check(_ app: URL, is version: String) throws {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == ServeAppBundle.Spec.menuBar.identifier,
              info?["CFBundleShortVersionString"] as? String == version else {
            throw Failure.wrongContent("it is not mirroir \(version)")
        }
        if let problem = run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) {
            throw Failure.wrongContent(problem)
        }
        // A binary this macOS cannot run would leave the owner with no mirroir at all.
        if let problem = run(ServeAppBundle.executablePath(in: app.path, spec: .menuBar), ["--version"]) {
            throw Failure.wrongContent("it does not start on this Mac (\(problem))")
        }
    }

    private func updateAgent() -> String? {
        guard let options = agentOptions() else { return nil }
        return run(ServeAppBundle.executablePath(in: appPath, spec: .menuBar),
                   [InstallAgentCommand.commandName] + options + [InstallAgentCommand.startFlag])
    }

    /// Run `tool`; what went wrong, or nil when it exits 0.
    private func run(_ tool: String, _ arguments: [String]) -> String? {
        switch ChildProcess.run(executable: URL(fileURLWithPath: tool), arguments: arguments,
                                timeoutSeconds: Self.toolTimeoutSeconds) {
        case .exited(0, _, _): return nil
        case .exited(let status, _, let errors):
            let said = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return said.isEmpty ? "exit code \(status)" : said
        case .timedOut: return "no answer after \(Self.toolTimeoutSeconds) seconds"
        case .cannotStart(let why): return why
        }
    }

    // MARK: - After it

    /// Open the app that replaced this one, then call `quit`. In this order: once this app quits, macOS ends
    /// every process it started, so nothing would be left to open the other.
    @MainActor
    static func relaunch(appPath: String, quit: @escaping @MainActor () -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: appPath), configuration: configuration) { _, error in
            if let error { DebugLog.persist("menu", "the updated app did not open: \(error.localizedDescription)") }
            Task { @MainActor in quit() }
        }
    }
}
