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
// ABOUTME: Marks a tool call as the live viewer's for the duration of the call, on the thread that runs it.
// ABOUTME: Such a call is size-checked against the viewer's frame, never writes WindowSizeLedger, and skips tap's report reads.

import CoreGraphics
import Foundation

/// The viewer call a tool handler is running inside, if any. Bound with
/// `ViewerCallScope.$current.withValue(_:operation:)` around
/// `MCPServer.handleRequest` by the viewer alone: nothing a remote client
/// sends can set it.
enum ViewerCallScope {

    /// What the viewer says about one call.
    struct Call: Sendable, Equatable {
        /// The window size, in points, of the frame the call's coordinates
        /// were computed on; nil for a call with no coordinates.
        let frameWindowSize: CGSize?
    }

    /// The viewer call being served on this thread, or nil for anyone else's.
    @TaskLocal static var current: Call?
}
