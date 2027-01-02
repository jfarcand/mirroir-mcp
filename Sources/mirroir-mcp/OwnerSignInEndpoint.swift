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
// ABOUTME: What a browser that is not signed in gets on the owner's page: a way to ask for a code, and a field to type it.
// ABOUTME: It reads the same whether or not anything is shared, and names neither the Mac nor its relay.

import Foundation
import HelperLib

enum OwnerSignInEndpoint {

    static func respond(to request: HTTPRequest, peer: PeerAddress, routes: OwnerRoutes) -> HTTPResponse {
        let waiting = SharingCookies.ownerAsking.value(in: request)
        let address = routes.publicURL.origin + OwnerPagePath.sharing
        guard request.method == "POST" else {
            switch waiting.map(routes.signIn.standing(of:)) ?? .none {
            case .waiting: return OwnerPages.code(address: address, wrongCode: false)
            case .over: return OwnerPages.requestOver
            case .none: return OwnerPages.signIn
            }
        }
        guard case .success(let fields) = OAuthHTTP.formFields(of: request) else { return OwnerPages.notFromHere }
        switch OwnerForm(fields) {
        case .signIn: return ask(request, waiting: waiting, peer: peer, routes: routes)
        case .code:
            guard let waiting else { return OwnerRoutes.seeOther() }
            return submit(fields[OAuthPages.codeField] ?? "", waiting: waiting, address: address, routes: routes)
        case .end, .stopAll, .signOut: return OwnerPages.nothingChanged
        case nil: return OwnerPages.notFromHere
        }
    }

    private static func ask(_ request: HTTPRequest, waiting: String?, peer: PeerAddress, routes: OwnerRoutes) -> HTTPResponse {
        let waiting = waiting ?? HostCookie.freshValue()
        let label = BrowserLabel.describe(request.headers["user-agent"])
        guard routes.signIn.ask(waiting: waiting, label: label, address: peer.host) else {
            return OwnerPages.tooManyRequests(retryAfter: TimingConstants.oauthApprovalLifetimeSeconds)
        }
        return OwnerRoutes.seeOther(cookies: [
            SharingCookies.ownerAsking.header(waiting, lifetime: TimingConstants.oauthApprovalLifetimeSeconds)])
    }

    private static func submit(_ typed: String, waiting: String, address: String, routes: OwnerRoutes) -> HTTPResponse {
        // A page left open from before: nothing was typed, so nothing is counted.
        guard !typed.isEmpty else { return OwnerRoutes.seeOther() }
        switch routes.signIn.submit(waiting: waiting, typed: typed) {
        case .signedIn(let cookie):
            return OwnerRoutes.seeOther(cookies: [
                SharingCookies.owner.header(cookie, lifetime: TimingConstants.sharingSignInMaxSeconds),
                SharingCookies.ownerAsking.expired])
        case .wrongCode: return OwnerPages.code(address: address, wrongCode: true)
        case .over, .none: return OwnerRoutes.seeOther()
        case .notSaved: return OwnerPages.signInNotSaved
        }
    }
}
