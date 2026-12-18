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
// ABOUTME: Settings of the certificate `serve --relay` obtains by ACME: the directory, a contact address, an extra CA file
// ABOUTME: for a test directory, and the explicit agreement to the authority's terms that turns it on. Flags win over settings.

import Foundation

extension EnvConfig {

    // MARK: - ACME

    /// Let's Encrypt's production directory, the default authority.
    public static let letsEncryptDirectoryURL = "https://acme-v02.api.letsencrypt.org/directory"

    /// Whether you agreed to the ACME authority's terms of service (`--acme-agree-tos`). It turns
    /// on certificate issuance for `serve --relay`; the account is created with that agreement only.
    public static var acmeAgreeTOS: Bool {
        readBool("acmeAgreeTOS", default: false)
    }

    /// The ACME directory certificates are ordered from (`--acme-directory`).
    public static var acmeDirectoryURL: String {
        readString("acmeDirectoryURL", default: letsEncryptDirectoryURL)
    }

    /// An email address the authority may write to about the account (`--acme-email`). Empty sends none.
    public static var acmeContactEmail: String {
        readString("acmeContactEmail", default: "")
    }

    /// A PEM file of CA certificates trusted for the ACME directory's own certificate, instead of the
    /// system roots (`--acme-ca-file`), for a test authority such as Pebble. Empty trusts the system roots alone.
    public static var acmeCAFile: String {
        (readString("acmeCAFile", default: "") as NSString).expandingTildeInPath
    }
}
