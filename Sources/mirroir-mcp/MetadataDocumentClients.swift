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
// ABOUTME: Confirms a metadata-document client once the owner approved: fetches its document, checks the redirect URI
// ABOUTME: against it and stores the row; a stored row past its refresh time is fetched again, and kept if the host is down.

import Foundation
import HelperLib

/// The step between the owner's approval and the code for a client whose id
/// is a URL. Nothing is fetched before the owner authenticated, so an
/// anonymous caller can never make this server send a request.
enum MetadataDocumentClients {

    /// Fetch and store the document of `approved.client` when it needs it:
    /// never fetched, or stored but due a refresh. Returns the page to show
    /// instead of a code, or nil when the client is confirmed.
    static func confirm(_ approved: OAuthAuthorizeEndpoint.Approved, context: OAuthServerContext) -> HTTPResponse? {
        let client = approved.client
        guard client.registration == .metadataDocument else { return nil }
        let now = context.clients.currentDate
        if approved.verified, let refreshAt = client.refreshAt, refreshAt > now { return nil }
        let host = URLComponents(string: client.clientID)?.host ?? "?"
        guard case .success(let url) = CIMDDocument.checkURL(client.clientID) else {
            return refused("The application's client_id is not a usable metadata document URL.")
        }
        switch context.metadataFetcher.fetch(url) {
        case .unreachable(let reason):
            DebugLog.persist("oauth", "metadata document at \(host) unreachable: \(reason)")
            guard approved.verified else {
                return OAuthPages.message(503, title: "Application unavailable",
                                          text: "The application's description could not be fetched. Try again later.")
            }
            return nil
        case .refused(let reason):
            DebugLog.persist("oauth", "metadata document at \(host) refused: \(reason)")
            return refused("The application's description was refused: \(reason).")
        case .document(let body, let maxAge):
            let checked = CIMDDocument.client(from: body, url: client.clientID, now: now, maxAge: maxAge,
                                              inactivity: context.clients.inactivityLifetime)
            let fetched: OAuthClient
            switch checked {
            case .failure(let refusal):
                DebugLog.persist("oauth", "metadata document at \(host) invalid: \(refusal.reason)")
                return refused("The application's description is invalid: \(refusal.reason).")
            case .success(let valid):
                fetched = valid
            }
            guard RedirectURIRules.matchesAny(requested: approved.redirectURI, registered: fetched.redirectURIs) else {
                return refused("This application asked to return to an address its description does not list.")
            }
            do {
                try context.clients.storeMetadataDocument(fetched)
            } catch {
                DebugLog.persist("oauth", "metadata document client \(host) not stored: \(error)")
                return OAuthPages.message(500, title: "Not stored", text: "The application could not be recorded.")
            }
            DebugLog.log("oauth", "metadata document client \(host) stored")
            return nil
        }
    }

    private static func refused(_ text: String) -> HTTPResponse {
        OAuthPages.message(400, title: "Application refused", text: text)
    }
}
