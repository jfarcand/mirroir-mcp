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
// ABOUTME: Tests that serve's startup configuration log shows the settings its command line set,
// ABOUTME: relay and ACME included, in place of the settings.json values they override.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class ServeConfigSettingsTests: XCTestCase {

    private let relayFlags = ["--public-url", "https://k7q2m4xw3nbv5hty.relay.example", "--relay"]

    /// The dump line of `key`: its key padded to the column, then the value.
    private func line(_ key: String, _ value: String, in dump: String) -> Bool {
        dump.contains("\(key.padding(toLength: 30, withPad: " ", startingAt: 0)) \(value)")
    }

    func testTheRelayAndACMEFlagsReachTheStartupLog() throws {
        let config = try ServeCommand.parseArguments(relayFlags + [
            "--acme-agree-tos", "--acme-directory", "https://127.0.0.1:14000/dir",
            "--acme-email", "ops@relay.example", "--acme-ca-file", "/tmp/pebble.pem",
            "--relay-ca-file", "/tmp/relay.pem"])
        let dump = EnvConfig.formattedConfigDump(overrides: ServeConfigSettings.values(of: config))
        XCTAssertTrue(line("serveRelay", "true", in: dump), dump)
        XCTAssertTrue(line("acmeAgreeTOS", "true", in: dump), dump)
        XCTAssertTrue(line("acmeDirectoryURL", "https://127.0.0.1:14000/dir", in: dump), dump)
        XCTAssertTrue(line("acmeContactEmail", "ops@relay.example", in: dump), dump)
        XCTAssertTrue(line("acmeCAFile", "/tmp/pebble.pem", in: dump), dump)
        XCTAssertTrue(line("relayCAFile", "/tmp/relay.pem", in: dump), dump)
        XCTAssertTrue(line("servePublicURL", "https://k7q2m4xw3nbv5hty.relay.example", in: dump), dump)
    }

    func testThePublicAndViewerFlagsReachTheStartupLog() throws {
        let config = try ServeCommand.parseArguments([
            "--public-url", "https://phone.example:8443", "--public-port", "9443",
            "--tls-cert", "/tmp/chain.pem", "--tls-key", "/tmp/key.pem",
            "--viewer", "--viewer-port", "7001", "--vnc-port", "7002"])
        let values = ServeConfigSettings.values(of: config)
        XCTAssertEqual(values["servePublicURL"], "https://phone.example:8443")
        XCTAssertEqual(values["servePublicPort"], "9443")
        XCTAssertEqual(values["serveTLSCertificate"], "/tmp/chain.pem")
        XCTAssertEqual(values["serveTLSKey"], "/tmp/key.pem")
        XCTAssertEqual(values["viewer"], "true")
        XCTAssertEqual(values["viewerPort"], "7001")
        XCTAssertEqual(values["vncPort"], "7002")
        XCTAssertEqual(values["serveRelay"], "false")
        XCTAssertEqual(values["acmeAgreeTOS"], "false")
    }

    func testAPlainServeReportsEveryPartOff() throws {
        let values = ServeConfigSettings.values(of: try ServeCommand.parseArguments([]))
        XCTAssertEqual(values["servePublicURL"], "(off)")
        XCTAssertEqual(values["serveRelay"], "false")
        XCTAssertEqual(values["acmeAgreeTOS"], "false")
        XCTAssertEqual(values["viewer"], "false")
        XCTAssertNil(values["acmeDirectoryURL"])
    }

    func testWithoutOverridesTheDumpKeepsTheSettingsValues() {
        XCTAssertEqual(EnvConfig.formattedConfigDump(), EnvConfig.formattedConfigDump(overrides: [:]))
        XCTAssertTrue(line("serveRelay", "\(EnvConfig.serveRelay)", in: EnvConfig.formattedConfigDump()))
    }
}
