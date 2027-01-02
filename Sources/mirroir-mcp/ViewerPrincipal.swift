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
// ABOUTME: Who a viewer session belongs to: this Mac's owner, a browser the owner let in, an application, or a guest.
// ABOUTME: Never optional and never defaulted, so a guest cannot be taken for the owner by leaving something out.

import Foundation
import HelperLib

/// A guest who watches. They send nothing to the phone and receive its
/// picture and whether it is paused, nothing else.
struct GuestWatcher: Sendable {
    let identity: GuestIdentity
    /// The name the page gave itself, which tells two windows of one browser apart.
    let page: String?
    /// Whether the share is live and this browser is the one let in to it.
    /// Asked under the hub's lock at the moment the session joins, then every
    /// second: it reads memory only and calls nobody.
    let mayWatch: @Sendable () -> Bool
    /// How often this share may still ask for costly work, whatever connection asks.
    let budget: GuestRequestBudget
    /// Told outside every lock that the connection joined, and which one of the same share it replaced.
    let joined: @Sendable (_ connection: UInt64, _ replaced: UInt64?) -> Void
    /// Told that a connection that joined is gone.
    let left: @Sendable (_ connection: UInt64) -> Void
}

/// Who a viewer session belongs to.
enum ViewerPrincipal: Sendable {
    /// Someone who proved the VNC password of this Mac: the owner.
    case owner
    /// A browser on this Mac; the session ends once the closure says it is no longer let in.
    case browser(isStillLetIn: @Sendable () -> Bool)
    /// A page or an application with an OAuth access token; the session ends with the token.
    case application(ViewerSessionAuthority)
    /// A guest of a share.
    case guest(GuestWatcher)

    var guest: GuestWatcher? {
        if case .guest(let watcher) = self { return watcher }
        return nil
    }

    /// The access token of an application's session.
    var authority: ViewerSessionAuthority? {
        if case .application(let authority) = self { return authority }
        return nil
    }

    /// What the session may do on this Mac. Nil is the owner, who may do everything.
    var rules: (@Sendable () -> CallerRules)? {
        switch self {
        case .owner, .browser: return nil
        case .application(let authority): return authority.rules
        case .guest: return { .lookOnly }
        }
    }

    /// Whether the session may go on, for those asked every second; an
    /// application's token is asked of its own gate instead.
    var isStillLetIn: (@Sendable () -> Bool)? {
        switch self {
        case .owner, .application: return nil
        case .browser(let isStillLetIn): return isStillLetIn
        case .guest(let watcher): return watcher.mayWatch
        }
    }
}
