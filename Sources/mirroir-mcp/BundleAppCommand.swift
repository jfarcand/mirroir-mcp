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
// ABOUTME: `mirroir-mcp bundle-app`: packages this binary as mirroir-mcp.app, signed ad hoc, plus the robot icon as a PNG.
// ABOUTME: mcpb/build-mcpb.sh runs it so the Claude extension ships the server inside a named bundle with an icon.

import Foundation

/// A parsed `bundle-app` command line.
struct BundleAppConfig: Equatable {
    /// Where the `.app` goes.
    let appPath: String
    /// Where the PNG icon goes, when one is asked for.
    let iconPath: String?
    /// The names the bundle carries: the extension's server, or the menu bar app.
    var spec = ServeAppBundle.Spec.extensionServer
}

/// Builds the app bundle the Claude extension (.mcpb) ships the server in.
///
/// Claude starts an extension's server through a helper that disclaims
/// responsibility, so macOS lists the server itself in Privacy & Security. In
/// a bundle it is listed as "mirroir-mcp" with the robot icon instead of a bare
/// "exec". The bundle is built by the binary it wraps, from the same
/// `ServeAppBundle` and `ServeAppIcon` the serve agent uses.
///
/// With `--menu-bar` it builds mirroir.app instead, the menu bar app people download.
///
/// Usage: `mirroir-mcp bundle-app --app <path.app> [--menu-bar] [--icon <path.png>]`
enum BundleAppCommand {

    /// The word after `mirroir-mcp`.
    static let commandName = "bundle-app"

    /// The PNG icon's size: the largest one the bundle's .icns carries.
    static var iconPixels: Int { ServeAppIcon.pixelSizes.max() ?? Int(ServeAppIcon.viewBox) }

    /// Signs ad hoc: a release built on CI has no developer identity, and the
    /// login-keychain certificate `install-agent` uses belongs to one Mac.
    static let adHocIdentity = "-"

    static var usage: String {
        """
        Usage: mirroir-mcp \(commandName) --app <path.app> [--menu-bar] [--icon <path.png>]

        Copies this binary into an app bundle named "\(ServeAppBundle.Spec.extensionServer.displayName)"
        (identifier \(ServeAppBundle.Spec.extensionServer.identifier)), with the robot icon, and signs
        it ad hoc. mcpb/build-mcpb.sh runs it to build the Claude extension, so
        System Settings lists the server by name and icon when it asks for
        Accessibility and Screen Recording.

        Options:
          --app <path>   Where to write the .app (replaced when present)
          --menu-bar     Build the menu bar app instead, named "\(ServeAppBundle.Spec.menuBar.displayName)"
                         (identifier \(ServeAppBundle.Spec.menuBar.identifier))
          --icon <path>  Also write the icon as a \(iconPixels)x\(iconPixels) PNG
          --help, -h     Show this help
        """
    }

    /// Parse a `bundle-app` command line.
    ///
    /// - Throws: `CLIArgumentError` for an unknown option, a missing value, a
    ///   missing `--app`, or an `--app` path that does not end in `.app`.
    static func parseArguments(_ args: [String]) throws -> BundleAppConfig {
        var appPath: String?
        var iconPath: String?
        var spec = ServeAppBundle.Spec.extensionServer
        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--app", "--icon":
                let value = try CLIArguments.value(after: arg, in: args, at: &i)
                if arg == "--app" { appPath = value } else { iconPath = value }
            case "--menu-bar":
                spec = .menuBar
            default:
                throw CLIArguments.unrecognized(arg, command: commandName)
            }
            i += 1
        }
        guard let appPath else {
            throw CLIArgumentError.missingArgument("--app <path.app>", command: commandName)
        }
        guard appPath.hasSuffix(".app") else {
            throw CLIArgumentError.invalidValue(flag: "--app", value: appPath, expected: "a path ending in .app")
        }
        return BundleAppConfig(appPath: appPath, iconPath: iconPath, spec: spec)
    }

    static func run(arguments: [String]) -> Int32 {
        let config: BundleAppConfig
        do {
            config = try parseArguments(arguments)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }
        do {
            try build(config: config, executable: InstallAgentCommand.invokedExecutablePath(),
                      version: MirroirVersion.current) {
                ServeSigningIdentity.sign($0, fingerprint: adHocIdentity)
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }
        print(config.appPath)
        return 0
    }

    /// Build the extension's bundle around `executable` and write the icon.
    ///
    /// - Parameter sign: signs the bundle at the path it is given; nil on success.
    /// - Throws: `ServeAppBundle.BuildError` or `ServeAppIcon.WriteError`.
    static func build(config: BundleAppConfig, executable: String, version: String,
                      sign: (String) -> String?) throws {
        let resolved = (executable as NSString).resolvingSymlinksInPath
        try ServeAppBundle.build(at: config.appPath, executable: resolved, version: version,
                                 spec: config.spec, sign: sign)
        if let iconPath = config.iconPath {
            try ServeAppIcon.writePNG(to: iconPath, pixels: iconPixels)
        }
    }
}
