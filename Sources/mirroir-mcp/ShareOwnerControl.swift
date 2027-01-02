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
// ABOUTME: Does what the owner asks at the Mac: through a running serve when one answers, else on the files for what only cuts.
// ABOUTME: Sharing with someone needs serve, which knows the address of the link and shows the iPhone.

import Foundation
import HelperLib

/// The requests that get one answer, done here.
struct ShareOwnerService {
    let engine: SharingEngine
    let signIn: OwnerSignIn
    /// `https://` and the host guests reach this Mac by; nil in a command that runs without serve.
    let origin: String?

    static let needsServe = "Guests cannot reach this Mac now. Open mirroir in the menu bar, or run mirroir-mcp serve "
        + "with its public address. If you just started it, wait until its certificate is there, then try again."

    func perform(_ request: ShareRequest) -> ShareReply {
        do {
            return try answer(to: request)
        } catch {
            return .refused(error.localizedDescription)
        }
    }

    func view() -> SharingView {
        SharingView(list: engine.list(), signIns: signIn.desk.waiting(),
                    browsers: signIn.store.all().map(SignedInBrowser.init),
                    page: origin.map { $0 + OwnerPagePath.sharing })
    }

    private func answer(to request: ShareRequest) throws -> ShareReply {
        switch request {
        case .list, .watch: return .view(view())
        case .events(let id):
            guard let record = engine.log.record(id) else { return .gone }
            return .events(record.events, connectedSince: engine.log.isServe ? record.visits.connectedSince : nil)
        case .share(let name, let seconds):
            guard let origin else { return .refused(Self.needsServe) }
            return link(try engine.share(with: name, lasting: seconds), at: origin)
        case .newLink(let id):
            guard let origin else { return .refused(Self.needsServe) }
            return link(try engine.newLink(for: id), at: origin)
        case .moreTime(let id, let seconds):
            guard origin != nil else { return .refused(Self.needsServe) }
            let share = try engine.extend(id, lasting: seconds)
            return .moreTime(name: share.name, endsAt: share.endsAt)
        case .end(let id): return engine.end(id, from: .mac).map(ShareReply.ended) ?? .gone
        case .endAll: return .ended(engine.endAll(from: .mac))
        case .refuse(let id): return engine.refuse(id) ? .done : .gone
        case .refuseSignIn(let id): return signIn.refuse(id) ? .done : .gone
        case .signOut(let id):
            guard signIn.store.all().contains(where: { $0.id == id }) else { return .gone }
            defer { engine.changed() }
            try signIn.store.signOut(id)
            return .done
        case .signOutAll:
            defer { engine.changed() }
            try signIn.store.signOutAll()
            return .done
        case .admit, .signIns: return .refused(Self.needsServe)
        }
    }

    private func link(_ made: (share: Share, token: String), at origin: String) -> ShareReply {
        .link(name: made.share.name, url: origin + GuestPath.link(token: made.token), endsAt: made.share.endsAt)
    }
}

/// What the commands and the app use.
struct ShareOwnerControl {
    var directory = SharingStateFile.defaultDirectory

    static let nothingEnded = "Nothing has ended: it could not be saved, so sharing goes on once mirroir runs again. "
        + "Make sure ~/.mirroir-mcp/sharing can be written, then try again."

    /// - Throws: when neither serve nor the files could be used. What was asked
    ///   and not done is a `ShareReply`.
    func perform(_ request: ShareRequest) throws -> ShareReply {
        do {
            return try ShareSocketClient(directory: directory).perform(request)
        } catch ApprovalSocketError.noServe {
            let engine = SharingEngine(directory: directory, isServe: false)
            engine.log.forgetOld()
            let signIn = OwnerSignIn(store: OwnerBrowserStore(directory: directory), changed: {})
            let reply = ShareOwnerService(engine: engine, signIn: signIn, origin: nil).perform(request)
            // Serve remembers an end it could not save. Here nothing does, so nothing has ended.
            if case .ended(let result) = reply, result.outcome == .notSaved { return .refused(Self.nothingEnded) }
            return reply
        }
    }
}
