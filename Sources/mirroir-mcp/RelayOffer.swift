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
// ABOUTME: What the relay says it offers: who may sign up, and the plans on sale with their time and price.
// ABOUTME: Read from the relay's plans.json; anything unexpected in it is no answer, and the app then offers no plan.

import Foundation

/// A plan of the relay, as `plans.json` lists it.
struct RelayPlan: Equatable, Sendable, Decodable {
    /// What a plan costs a month, in the smallest unit of its currency: cents of a dollar.
    struct Price: Equatable, Sendable, Decodable {
        let amount: Int
        let currency: String
    }

    let name: String
    let sessionHours: Int
    let sessionMinutes: Int
    let weekHours: Int
    let weekMinutes: Int
    /// nil for the plan every account starts with, which asks for no payment.
    let month: Price?

    private enum CodingKeys: String, CodingKey {
        case name, month
        case sessionHours = "session_hours"
        case sessionMinutes = "session_minutes"
        case weekHours = "week_hours"
        case weekMinutes = "week_minutes"
    }

    private static let maxName = 32

    /// Whether every value is one the window can show.
    fileprivate var isShowable: Bool {
        !name.isEmpty && name.count <= Self.maxName && name.utf8.allSatisfy { (0x21...0x7e).contains($0) }
            && min(sessionHours, sessionMinutes, weekHours, weekMinutes) > 0
            && month.map { $0.amount > 0 && $0.currency.count == 3 && $0.currency.allSatisfy(\.isLetter) } ?? true
    }
}

/// What the relay offers someone who turns it on.
struct RelayOffer: Equatable, Sendable {
    /// What turning the relay on shows first.
    enum Step: Equatable, Sendable { case invitation, plans, pair }

    /// Whether the relay takes only people it invited.
    let byInvitation: Bool
    /// The plan every account starts with, then each that can be bought; empty while none can.
    let plans: [RelayPlan]

    /// The most plans the window has room for. A longer list is not shown in part.
    static let maxPlans = 4
    /// What the app does with a relay that does not say what it offers.
    static let unknown = RelayOffer(byInvitation: true, plans: [])

    private struct Answer: Decodable {
        let signUp: String
        let plans: [RelayPlan]
        private enum CodingKeys: String, CodingKey {
            case plans
            case signUp = "sign_up"
        }
    }

    /// The offer `data` holds; nil when it is not one the app understands.
    static func read(_ data: Data) -> RelayOffer? {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data),
              ["open", "invitation"].contains(answer.signUp) else { return nil }
        let plans = answer.plans
        let isChoice = plans.count > 1 && plans.count <= maxPlans && plans.allSatisfy(\.isShowable)
            && plans.first?.month == nil && plans.dropFirst().allSatisfy { $0.month != nil }
        guard plans.isEmpty || isChoice else { return nil }
        return RelayOffer(byInvitation: answer.signUp == "invitation", plans: plans)
    }

    var firstStep: Step { byInvitation ? .invitation : afterInvitation }
    /// What comes once the person has an invitation, or needs none.
    var afterInvitation: Step { plans.isEmpty ? .pair : .plans }
}

/// Asks the relay what it offers.
enum RelayOfferClient {
    /// Seconds before the app goes on without an answer: someone is waiting in front of the window.
    static let timeoutSeconds: Double = 5
    /// The most bytes an answer may have.
    static let maxBytes = 65_536
    static let path = "/plans.json"

    /// What the relay at `relayURL` offers; nil when it does not say. Slow. No cookie, no cache, and a
    /// redirect is an answer it does not take.
    static func offer(relayURL: String, transport: (any RemoteTransport)? = nil) -> RelayOffer? {
        guard let endpoint = try? RelayEndpoint(relayURL), let url = URL(string: endpoint.url + path) else { return nil }
        let request = RemoteRequest(method: "GET", url: url, headers: ["Accept": "application/json"])
        let session = URLSession(configuration: configuration())
        defer { session.finishTasksAndInvalidate() }
        let answer = (transport ?? URLSessionRemoteTransport(session: session))
            .send(request, timeoutSeconds: timeoutSeconds)
        guard case .success(let reply) = answer, reply.status == 200, reply.body.count <= maxBytes else { return nil }
        return RelayOffer.read(reply.body)
    }

    private static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return configuration
    }
}
