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
// ABOUTME: The clients of the viewer hub and who may take a place among them. A value the hub keeps under its lock.
// ABOUTME: A share has one session: a second takes the first one's place. Guests never take the owner's last place.

import HelperLib

struct ViewerClientTable {

    /// What became of a client that asked for a place.
    enum Outcome {
        /// No place, or a guest whose share is over.
        case refused
        /// - Parameters:
        ///   - first: It is the only client.
        ///   - replaced: The session of the same share it took the place of, to be closed.
        case added(first: Bool, replaced: (any ViewerHubClient)?)
    }

    let maxClients: Int
    private(set) var clients: [UInt64: any ViewerHubClient] = [:]
    /// The clients that take H.264.
    var videoClients: Set<UInt64> = []

    init(maxClients: Int) { self.maxClients = maxClients }

    var isEmpty: Bool { clients.isEmpty }
    var all: [any ViewerHubClient] { Array(clients.values) }
    var guests: [any ViewerHubClient] { clients.values.filter { $0.principal.guest != nil } }

    /// The clients sent every encoded frame.
    var takingVideo: [any ViewerHubClient] { videoClients.compactMap { clients[$0] } }

    func guests(of share: ShareID) -> [any ViewerHubClient] {
        clients.values.filter { $0.principal.guest?.identity.share == share }
    }

    /// Whether a guest of `share` can have a place: their own earlier one, or one that is free for guests.
    func hasPlace(forGuestOf share: ShareID) -> Bool {
        !guests(of: share).isEmpty || clients.count < maxClients
            && guests.count < maxClients - TimingConstants.sharingPlacesKeptForOwner
    }

    /// Give `client` a place. A guest is asked about here, where an End that
    /// comes after finds the client, and one that came before refuses it.
    mutating func add(_ client: any ViewerHubClient) -> Outcome {
        guard let guest = client.principal.guest else {
            guard clients.count < maxClients else { return .refused }
            clients[client.clientID] = client
            return .added(first: clients.count == 1, replaced: nil)
        }
        guard guest.mayWatch(), hasPlace(forGuestOf: guest.identity.share) else { return .refused }
        let replaced = guests(of: guest.identity.share).first
        let wasEmpty = clients.isEmpty
        if let replaced { _ = remove(replaced.clientID) }
        clients[client.clientID] = client
        return .added(first: wasEmpty, replaced: replaced)
    }

    /// Take a client out. False when it has no place, as after it was replaced.
    mutating func remove(_ id: UInt64) -> Bool {
        videoClients.remove(id)
        return clients.removeValue(forKey: id) != nil
    }
}
