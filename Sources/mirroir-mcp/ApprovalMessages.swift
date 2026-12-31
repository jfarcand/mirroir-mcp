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
// ABOUTME: What serve and `mirroir-mcp auth approve` say to each other over the local approval socket, one JSON line each.
// ABOUTME: A request's description holds its code: this socket and the owner's terminal are the only places it goes.

import Foundation
import HelperLib

/// One waiting authorization request, as the owner's terminal lists it.
struct ApprovalSummary: Codable, Equatable, Sendable {
    let clientName: String
    let clientID: String
    /// The host the browser goes back to.
    let redirectHost: String
    /// The owner gave the client its name, or it ships with the server.
    let nameIsVerified: Bool
    let resource: String
    let scope: String
    /// Every redirect of the client is on the machine its browser runs on.
    let loopbackOnly: Bool
    /// The address the request came from, as the listener saw it.
    let address: String
    let ageSeconds: Int
    /// What the owner will let the app do once its code is typed. Nil from a serve older than these
    /// rules, which cannot be told of a choice either.
    let rules: CallerRules?
    /// The request's code, in groups: the owner types it on the request's page.
    let code: String

    /// The description of `request`, asked from `address` `ageSeconds` ago,
    /// whose code is `code`. Every value the client supplied is made
    /// printable and cut short.
    init(_ request: OAuthAuthorizeEndpoint.Approved, address: String, ageSeconds: Int, code: String) {
        let limit = TimingConstants.oauthApprovalMaxFieldCharacters
        clientName = TerminalText.clean(request.client.name, max: limit)
        clientID = TerminalText.clean(request.client.clientID, max: limit)
        redirectHost = TerminalText.clean(request.redirectHost, max: limit)
        nameIsVerified = request.nameIsVerified
        resource = TerminalText.clean(request.resource.identifier.canonical, max: limit)
        scope = TerminalText.clean(OAuthScope.render(request.scope), max: limit)
        loopbackOnly = request.loopbackOnly
        self.address = TerminalText.clean(address, max: limit)
        self.ageSeconds = ageSeconds
        rules = request.rules
        self.code = ApprovalCode.display(code)
    }
}

/// What `auth approve` sends to serve.
enum ApprovalRequest: Codable, Equatable, Sendable {
    /// The first line of a connection: someone is at the Mac, ready to judge requests.
    case wait
    /// Refuse every waiting request.
    case refuseAll
    /// Refuse the one waiting request that shows `code`; the wait goes on.
    /// The list pushed after it is the answer.
    case refuse(code: String)
    /// Let the app of the waiting request that shows `code` do what `rules` say, once its page sends
    /// the code. It approves nothing. The list pushed after it is the answer.
    case choose(code: String, rules: CallerRules)
    /// The first line of a connection of its own: the owner asks for the iPhone from the menu.
    case connectPhone
}

/// What serve sends to `auth approve`.
enum ApprovalReply: Codable, Equatable, Sendable {
    /// The wait began and ends by itself after `seconds`.
    case waiting(seconds: Int)
    /// Another `auth approve` is already waiting.
    case busy
    /// The waiting requests, sent each time they change.
    case pending([ApprovalSummary])
    /// The browser that opened a request sent its code: that request is approved.
    /// The name is the client's own unless `nameIsVerified`; `returnsTo` is the host its browser goes back to.
    case approved(clientName: String, nameIsVerified: Bool, returnsTo: String, address: String)
    case refused(count: Int)
    /// The wait ran its whole time.
    case timeLimit
    /// The answer to `connectPhone`: whether iPhone Mirroring is connected now.
    case phone(connected: Bool)
}
