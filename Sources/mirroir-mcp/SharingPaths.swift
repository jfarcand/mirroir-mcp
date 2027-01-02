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
// ABOUTME: The addresses of sharing on the public listener: the guest's pages, the picture, and the owner's page.
// ABOUTME: One place, so that the router, the pages, the links and the tests name the same ones.

import Foundation

/// The guest's addresses.
enum GuestPath {
    /// Where a link leads.
    static let share = "/share"
    /// Where the code is typed.
    static let code = "/share/code"
    /// The page with the picture.
    static let watch = "/watch"
    static let socket = "/watch/socket"
    static let state = "/watch/state"

    /// The query item that holds a link's token.
    static let tokenItem = "t"

    /// The path and query of the link with this token.
    static func link(token: String) -> String { share + "?" + tokenItem + "=" + token }
}

/// The owner's addresses.
enum OwnerPagePath {
    static let sharing = "/owner/sharing"
}
