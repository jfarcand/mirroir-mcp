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
// ABOUTME: What a browser signed in as the owner sees and does on the sharing page. Loading it changes nothing.
// ABOUTME: An action needs the page's own token, and the answer is always the page loaded again.

import Foundation
import HelperLib

enum OwnerSharingEndpoint {

    static func respond(to request: HTTPRequest, from session: OwnerSession, routes: OwnerRoutes) -> HTTPResponse {
        guard request.method == "POST" else { return page(request, session, routes) }
        guard case .success(let fields) = OAuthHTTP.formFields(of: request), let form = OwnerForm(fields) else {
            return OwnerPages.notFromHere
        }
        // Another tab signed this browser in already.
        if form == .signIn || form == .code { return OwnerRoutes.seeOther() }
        guard form.isProved(by: fields, session: session) else { return OwnerPages.nothingChanged }
        let view = fields[OwnerForm.viewField]
        switch form {
        case .end(let share): return end(share, view: view, session, routes)
        case .stopAll: return end(nil, view: view, session, routes)
        case .signIn, .code, .signOut: return signOut(session, routes)
        }
    }

    private static func page(_ request: HTTPRequest, _ session: OwnerSession, _ routes: OwnerRoutes) -> HTTPResponse {
        let query = (try? URLFormCodec.decode(request.query)) ?? [:]
        let list = routes.engine.list()
        let view = routes.views.view(query[OwnerForm.viewField], of: session.browser.id, showing: list)
        let context = OwnerPageContext(
            session: session, mac: routes.mac, view: view, clock: SharingText.Clock(now: list.at),
            keptDays: routes.engine.log.retentionDays, closing: Set(view.ends.keys.filter(routes.engine.log.isConnected)),
            isFromElsewhere: !SharingRequestCheck.comesFromOwnPage(request),
            isFromAnotherSite: !SharingRequestCheck.isOpenedByThePerson(request))
        if let asked = query[OwnerForm.shareField] {
            guard let id = ShareID(asked), let record = routes.engine.log.record(id) else { return OwnerRoutes.seeOther() }
            return OwnerSharePage.response(record, live: list.shares.first { $0.id == id },
                                           isUnreadable: list.isUnreadable, context)
        }
        return OwnerListPage(list: list, browsers: routes.signIn.all(), hasPicture: routes.hasPicture, context: context).response
    }

    /// End `share`, or every share when nil. An unknown view changes only where the answer is shown.
    private static func end(_ share: ShareID?, view: String?, _ session: OwnerSession, _ routes: OwnerRoutes) -> HTTPResponse {
        let hadBrowser = Set(routes.engine.list().shares.filter { $0.admittedAt != nil }.map(\.id))
        let ended = share.map { routes.engine.end($0, from: .page) } ?? routes.engine.endAll(from: .page)
        guard let ended else { return OwnerRoutes.seeOther() }
        let shown = routes.views.noted(OwnerView.LastEnd(asked: share, result: ended), hadBrowser: hadBrowser, in: view,
                                       of: session.browser.id, showing: routes.engine.list())
        return OwnerRoutes.seeOther("?\(OwnerForm.viewField)=\(shown.id)#\(OwnerPageContext.resultAnchor)")
    }

    private static func signOut(_ session: OwnerSession, _ routes: OwnerRoutes) -> HTTPResponse {
        routes.views.forget(session.browser.id)
        do {
            try routes.signIn.signOut(presenting: session.cookie)
            return OwnerRoutes.seeOther(cookies: [SharingCookies.owner.expired])
        } catch {
            DebugLog.persist("sharing", "a sign-out on the sharing page could not be saved: \(error)")
            var response = OwnerPages.signOutNotSaved
            response.cookies = [SharingCookies.owner.expired]
            return response
        }
    }
}
