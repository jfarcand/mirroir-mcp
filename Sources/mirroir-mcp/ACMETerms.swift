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
// ABOUTME: Reads the terms of service an ACME authority asks to be agreed to, from one GET of its directory.
// ABOUTME: No account key and no signed request: the relay terminal app shows the URL before the person accepts it.

import Foundation

/// The terms of an ACME authority, as its directory names them (RFC 8555 section 7.1.1, `meta.termsOfService`).
enum ACMETerms {

    /// The status a directory answers with.
    static let okStatus = 200

    /// The terms URL of the directory at `directoryURL`, or nil when it names none and so asks
    /// for no agreement.
    ///
    /// - Throws: `ACMEError.transport` when no answer came back, `.unexpected` for a status or a
    ///   body that is not a directory.
    static func fetch(directoryURL: URL, transport: any ACMEHTTPTransporting) throws -> String? {
        let response = try transport.send(url: directoryURL, body: nil)
        guard response.status == okStatus else {
            throw ACMEError.unexpected("the directory answered HTTP \(response.status)")
        }
        let directory: ACMEMessages.Directory
        do {
            directory = try JSONDecoder().decode(ACMEMessages.Directory.self, from: response.body)
        } catch {
            throw ACMEError.unexpected("the directory is not an ACME directory")
        }
        return directory.meta?.termsOfService
    }
}
