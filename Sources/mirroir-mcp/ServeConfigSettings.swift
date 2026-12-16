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
// ABOUTME: The settings serve runs with once its command line is parsed, keyed as settings.json names them.
// ABOUTME: The startup configuration log shows these in place of the settings.json values they override.

import Foundation
import HelperLib

/// What a parsed `serve` command line turns on, written the way the startup
/// configuration log writes each setting: a flag such as `--relay` wins over
/// `serveRelay` in settings.json, and the log must say what runs.
enum ServeConfigSettings {

    /// The viewer, public-mode and relay settings of `config`, by settings key.
    /// A part that is off reports only that it is off; its other settings are
    /// unused and keep the values settings.json gives.
    static func values(of config: ServeConfig) -> [String: String] {
        var values: [String: String] = ["viewer": "\(config.viewer != nil)"]
        if let viewer = config.viewer {
            values["viewerPort"] = "\(viewer.viewerPort)"
            values["vncPort"] = "\(viewer.vncPort)"
        }
        values["servePublicURL"] = config.publicMode?.publicURL.origin ?? "(off)"
        if let publicMode = config.publicMode {
            values["servePublicPort"] = "\(publicMode.port)"
            values["serveTLSCertificate"] = publicMode.certificatePath
            values["serveTLSKey"] = publicMode.keyPath
        }
        values["serveRelay"] = "\(config.relay != nil)"
        values["acmeAgreeTOS"] = "\(config.relay?.certificate != nil)"
        if let relay = config.relay {
            values["relayCAFile"] = relay.caFile ?? "(system roots)"
            if let acme = relay.certificate {
                values["acmeDirectoryURL"] = acme.directoryURL
                values["acmeContactEmail"] = acme.contact ?? "(none)"
                values["acmeCAFile"] = acme.caFile ?? "(system roots)"
            }
        }
        return values
    }
}
