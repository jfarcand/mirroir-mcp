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
// ABOUTME: CLI command `viewer`: opens the live viewer in the browser, already connected, or prints the one-time link.
// ABOUTME: The way in for a Mac without the menu bar app, and for a browser at the other end of a tunnel.

import AppKit
import Foundation
import HelperLib

/// `mirroir-mcp viewer [--print] [--url <address>] [--viewer-port <n>] [--token-file <path>]`.
enum ViewerCommand {

    static let commandName = "viewer"

    static var usage: String {
        """
            Usage: mirroir-mcp \(commandName) [--print] [--url <address>] [--viewer-port <n>] [--token-file <path>]

            Opens the live viewer of the running serve in your browser, already connected.
            The link works once, within \(Int(ViewerLink.validSeconds)) seconds.

              --print                 Print the link instead of opening it
              --url <address>         The page's address when it is not this Mac's own, e.g.
                                      http://localhost:8766/ at the far end of an SSH tunnel
              --viewer-port <n>       Port of a serve you started by hand (default: the agent's)
              --token-file <path>     Token file of a serve you started by hand (default: the agent's)
            """
    }

    struct Options: Equatable {
        var prints = false
        var url: String?
        var port: String?
        var tokenFile: String?
    }

    /// - Throws: `CLIArgumentError` for a refused command line.
    static func parseArguments(_ arguments: [String]) throws -> Options {
        var options = Options()
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--print":
                options.prints = true
            case "--url":
                let raw = try CLIArguments.value(after: argument, in: arguments, at: &index)
                guard let url = URL(string: raw), ["http", "https"].contains(url.scheme), url.host != nil,
                      url.fragment == nil else {
                    throw CLIArgumentError.invalidValue(flag: argument, value: raw, expected: "an http or https address")
                }
                options.url = raw
            case "--viewer-port":
                let raw = try CLIArguments.value(after: argument, in: arguments, at: &index)
                guard let port = UInt16(raw), port > 0 else {
                    throw CLIArgumentError.invalidValue(flag: argument, value: raw, expected: "a port number from 1 to 65535")
                }
                options.port = String(port)
            case "--token-file":
                options.tokenFile = (try CLIArguments.value(after: argument, in: arguments, at: &index) as NSString)
                    .expandingTildeInPath
            default:
                throw CLIArguments.unrecognized(argument, command: commandName)
            }
            index += 1
        }
        return options
    }

    /// Returns 0, 1 when there is no viewer or no usable token, or the usage exit code.
    static func run(arguments: [String]) -> Int32 {
        run(arguments: arguments, plistPath: InstallAgentPaths.live.plist, open: { NSWorkspace.shared.open($0) })
    }

    static func run(arguments: [String], plistPath: String, open: (URL) -> Bool,
                    print: (String) -> Void = { Swift.print($0) }) -> Int32 {
        let options: Options
        do { options = try parseArguments(arguments) } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }
        guard options.port != nil || DoctorViewerCheck.isOn(plistPath: plistPath) else {
            fputs("Error: the viewer is off. Turn it on with `mirroir-mcp install-agent --viewer`, or name the port "
                + "of a serve you started with --viewer-port.\n", stderr)
            return 1
        }
        let installed = ViewerPage.installed(plistPath: plistPath)
        let page = ViewerPage(address: options.port.map(ViewerPage.address(port:)) ?? installed.address,
                              tokenFile: options.tokenFile ?? installed.tokenFile)
        do {
            let link = try page.link(at: options.url)
            if options.prints {
                print(link)
                return 0
            }
            guard let url = URL(string: link), open(url) else {
                fputs("Error: no browser opened \(page.address). Use --print to get the link.\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}
