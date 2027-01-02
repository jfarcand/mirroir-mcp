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
// ABOUTME: What `mirroir-mcp auth` does with sharing: the browsers signed in as the owner, and ending everything at once.
// ABOUTME: Through the running serve, or in the files without it, like `mirroir-mcp share`.

import Foundation

enum AuthSharing {

    static func browsers(in directory: String) throws -> [SignedInBrowser] {
        try ShareCommand.view(ShareOwnerControl(directory: directory)).browsers
    }

    /// False when no browser has this id.
    static func signOut(_ id: UUID, in directory: String) throws -> Bool {
        switch try ShareOwnerControl(directory: directory).perform(.signOut(id)) {
        case .done: return true
        case .refused(let text): throw ShareCommand.Failure.refused(text)
        default: return false
        }
    }

    /// End every share and sign out every browser. Each is tried whatever becomes of the other.
    static func endEverything(in directory: String) throws -> String {
        let ended = Result { try ShareCommand.perform(.stop, directory: directory) }
        if case .refused(let text) = try ShareOwnerControl(directory: directory).perform(.signOutAll) {
            throw ShareCommand.Failure.refused(text)
        }
        return try ended.get() + " No browser is signed in as you."
    }
}
