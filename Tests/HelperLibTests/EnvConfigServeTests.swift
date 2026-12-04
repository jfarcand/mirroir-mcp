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
// ABOUTME: Tests the public-mode settings: their defaults under an empty settings file,
// ABOUTME: and their place in the config dump.

import XCTest
@testable import HelperLib

final class EnvConfigServeTests: XCTestCase {

    func testPublicModeIsOffByDefault() {
        XCTAssertEqual(EnvConfig.servePublicURL, "")
        XCTAssertEqual(EnvConfig.servePublicPort, 443)
        XCTAssertEqual(TimingConstants.servePublicPort, 443)
    }

    func testTheTLSFilesDefaultUnderTheConfigDirectory() {
        XCTAssertEqual(EnvConfig.serveTLSCertificate, PermissionPolicy.globalConfigDir + "/tls/fullchain.pem")
        XCTAssertEqual(EnvConfig.serveTLSKey, PermissionPolicy.globalConfigDir + "/tls/privkey.pem")
    }

    func testTheSettingsAreReadByTheirKeys() {
        let key = "serveTLSKey"
        let raw = EnvConfig.readString(key, default: "", settings: [key: "~/keys/privkey.pem"], env: [:])
        XCTAssertEqual(raw, "~/keys/privkey.pem")
        XCTAssertEqual(EnvConfig.readInt("servePublicPort", default: 443, settings: ["servePublicPort": 8443], env: [:]),
                       8443)
    }

    func testTheDumpListsEverySetting() {
        let dump = EnvConfig.formattedConfigDump()
        for key in ["servePublicURL", "servePublicPort", "serveTLSCertificate", "serveTLSKey"] {
            XCTAssertTrue(dump.contains(key), key)
        }
    }
}
