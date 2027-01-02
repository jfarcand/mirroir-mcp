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
// ABOUTME: Defaults for the live phone viewer: frame stream, H.264 encoder, ports, the VNC password brake, and input gestures.
// ABOUTME: The viewer* settings read these through EnvConfig.

/// The live viewer's capture and video defaults. Settings keys of the same
/// name (where one exists) are read through `EnvConfig`.
extension TimingConstants {

    /// Most frames per second the viewer's window stream delivers.
    public static let viewerMaxFps: Int = 30

    /// Average H.264 bitrate, in bits per second. 4 Mbit/s keeps a 30 fps
    /// phone-sized stream sharp and fits an ssh or Tailscale tunnel.
    public static let viewerVideoBitrate: Int = 4_000_000

    /// Longest gap between two H.264 keyframes, in seconds, so a decoder that
    /// lost a frame recovers without asking.
    public static let viewerKeyframeIntervalSeconds: Double = 10

    /// How often the frame stream re-reads the target window, in milliseconds,
    /// to follow a resize, a rotation or a target switch.
    public static let viewerGeometryPollMs: Int = 500

    /// Frames ScreenCaptureKit may hold for the stream (3 to 8). The stream
    /// keeps the latest frame and an encoder holds one or two in flight, so
    /// fewer would starve the capture of buffers.
    public static let viewerStreamQueueDepth: Int = 6

    /// First wait, in milliseconds, before restarting a stream that stopped
    /// or would not start; it doubles per consecutive failure.
    public static let viewerRestartBaseDelayMs: Int = 1_000

    /// Longest wait, in milliseconds, between two restart attempts.
    public static let viewerRestartMaxDelayMs: Int = 30_000

    // MARK: - Transport and input

    /// Default loopback port of the viewer's page and WebSocket.
    public static let viewerPort: Int = 8766

    /// Default loopback port of the native VNC listener. Not 5900: that is the
    /// Mac's own Screen Sharing.
    public static let vncPort: Int = 5901

    /// Default `viewerDragMode`.
    public static let viewerDragMode = "handback"

    /// First delay, in milliseconds, before a wrong VNC password is answered;
    /// it doubles with each consecutive failure.
    public static let viewerAuthFailureBaseDelayMs: Int = 500

    /// Longest delay, in milliseconds, before a wrong VNC password is answered.
    public static let viewerAuthFailureMaxDelayMs: Int = 8_000

    /// Consecutive wrong VNC passwords after which the port refuses every
    /// connection for a while.
    public static let viewerAuthLockoutThreshold: Int = 5

    /// First lockout, in seconds; each further lockout in a row doubles it.
    public static let viewerAuthLockoutSeconds: Int = 60

    /// Longest lockout, in seconds.
    public static let viewerAuthLockoutMaxSeconds: Int = 3_600

    /// Connections allowed at once that have not authenticated yet, so
    /// parallel guesses cannot outrun the failure delay.
    public static let viewerMaxPendingHandshakes: Int = 2

    /// Seconds a connection may take to authenticate before it is closed.
    /// VNC clients ask for the password once the challenge has arrived, so
    /// this includes a person typing it.
    public static let viewerHandshakeTimeoutSeconds: Int = 120

    /// Authenticated viewer clients served at once.
    public static let viewerMaxClients: Int = 8

    /// Seconds a new client waits for the first frame, which its ServerInit
    /// needs for the framebuffer size, before it is closed.
    public static let viewerFirstFrameTimeoutSeconds: Int = 5

    /// How often, in milliseconds, the hub reads the mirror's paused state and
    /// the Mac's pasteboard while a client is connected.
    public static let viewerStatusPollMs: Int = 1_000

    /// Side of the square tiles a non-H.264 client's updates are diffed in, in pixels.
    public static let viewerTileSize: Int = 64

    /// Bytes queued on one client's socket past which H.264 frames are dropped
    /// until the next keyframe.
    public static let viewerMaxSendBacklogBytes: Int = 4_000_000

    /// Seconds a client has to take what was sent before its connection was closed.
    public static let viewerCloseGraceSeconds: Double = 2

    /// Movement, in window points, under which a press and release is a tap.
    public static let viewerTapSlopPoints: Double = 8

    /// A press held this long, in milliseconds, without moving is a long press.
    public static let viewerLongPressMs: Int = 500

    /// Longest duration, in milliseconds, of one coalesced touch move.
    public static let viewerTouchMoveMaxMs: Int = 100

    /// Window points one wheel click scrolls.
    public static let viewerScrollStepPoints: Double = 40

    /// Duration, in milliseconds, of the swipe a batch of wheel clicks becomes.
    public static let viewerScrollSwipeMs: Int = 150

    /// Longest duration, in milliseconds, of the swipe a scroll-mode drag becomes.
    public static let viewerDragSwipeMaxMs: Int = 1_000
}
