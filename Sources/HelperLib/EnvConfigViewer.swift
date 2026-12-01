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
// ABOUTME: Settings for the live phone viewer: whether serve runs it, its two ports, how a drag reaches the phone,
// ABOUTME: the frame stream's rate and the H.264 bitrate.

extension EnvConfig {

    // MARK: - Viewer

    /// Most frames per second the viewer's window stream delivers (1 to 60).
    public static var viewerMaxFps: Int {
        min(max(readInt("viewerMaxFps", default: TimingConstants.viewerMaxFps), 1), 60)
    }

    /// Average H.264 bitrate of the viewer's video, in bits per second.
    public static var viewerVideoBitrate: Int {
        max(readInt("viewerVideoBitrate", default: TimingConstants.viewerVideoBitrate), 100_000)
    }

    /// Whether `mirroir-mcp serve` also runs the live viewer (same as `--viewer`).
    public static var viewer: Bool {
        readBool("viewer", default: false)
    }

    /// Loopback port of the viewer's page and WebSocket (`--viewer-port` overrides it).
    public static var viewerPort: Int {
        readInt("viewerPort", default: TimingConstants.viewerPort)
    }

    /// Loopback port of the native VNC listener (`--vnc-port` overrides it).
    public static var vncPort: Int {
        readInt("vncPort", default: TimingConstants.vncPort)
    }

    /// How a viewer press-and-drag reaches the phone: `handback` (the drag
    /// borrows the Mac's front app and pointer for its duration) or `scroll`
    /// (the drag is sent as a focus-free scroll). Anything else reads as
    /// `handback`.
    public static var viewerDragMode: String {
        let mode = readString("viewerDragMode", default: TimingConstants.viewerDragMode)
        return viewerDragModes.contains(mode) ? mode : TimingConstants.viewerDragMode
    }

    /// The values `viewerDragMode` accepts.
    public static let viewerDragModes: Set<String> = ["handback", "scroll"]
}
