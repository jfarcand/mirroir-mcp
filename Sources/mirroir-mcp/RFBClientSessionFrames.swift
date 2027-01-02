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
// ABOUTME: What one viewer client is sent: request-driven tile updates for pixel clients, every H.264 frame for video clients.
// ABOUTME: Resizes, the desktop name and mirroir's status ride in the same updates; a client that cannot resize is closed.

import Foundation
import HelperLib

extension RFBClientSession {

    /// Whether this client receives every video frame and status change
    /// without asking for each: mirroir's own page, which advertises the
    /// status pseudo-encoding.
    var isContinuous: Bool { capabilities.mirroirStatus }

    /// Answer a full-refresh request: a keyframe for a video client, the whole
    /// frame for a pixel client. A video client already waiting for a keyframe
    /// (the one asked when it joined) is not asked a second.
    func requestFullRefresh() {
        if videoActive {
            if needsKeyframe, keyframeAsked { return }
            needsKeyframe = true
            keyframeAsked = true
            hub.requestKeyframe()
        } else {
            fullRefreshRequested = true
        }
    }

    /// Runs on `queue`. Pixel clients: send what changed since their last
    /// update, once they asked for one and a frame is newer than what they
    /// have. A still screen keeps the request open until it changes.
    func serveFrame() {
        if phase == .handshaking {
            advanceHandshake()
            return
        }
        guard phase == .established else { return }
        // Video clients are sent encoded frames as the encoder delivers them.
        if videoActive { return }
        guard updateRequested, mayTakePixels, !mustWaitToSend, let frame = hub.latestFrame,
              hub.shows(frame.windowID, to: principal) else { return }
        var rects: [RFBEncodedRect] = []
        if frame.pixelWidth != framebufferWidth || frame.pixelHeight != framebufferHeight {
            guard let resize = resizeRect(width: frame.pixelWidth, height: frame.pixelHeight) else { return }
            rects.append(resize)
        }
        let fresh = frame.sequence != lastSentSequence || fullRefreshRequested || baseline == nil
        if fresh {
            let encoded = frame.withFrameView { view -> [RFBEncodedRect] in
                let dirty: [RFBRect]
                if let current = baseline, current.matches(view), !fullRefreshRequested {
                    dirty = current.changedRects(in: view)
                } else {
                    dirty = [view.bounds]
                    baseline = ViewerTileBaseline(copying: view, tileSize: tileSize)
                }
                baseline?.update(from: view, rects: dirty)
                return RFBRectEncoder.encode(view, dirtyRects: dirty, converter: converter,
                                             capabilities: capabilities)
            }
            guard let encoded else { return }
            guard principal.guest == nil || !encoded.contains(where: { $0.encoding == RFBEncoding.raw }) else {
                return close(reason: "in this pixel format the picture could only be sent uncompressed")
            }
            rects.append(contentsOf: encoded)
            lastSentSequence = frame.sequence
            fullRefreshRequested = false
        }
        rects.append(contentsOf: pseudoRects())
        guard !rects.isEmpty else { return }
        updateRequested = false
        sendUpdate(rects)
    }

    /// Runs on `queue`. Video clients: forward each encoded frame. A client
    /// whose socket fell behind skips frames, and then waits for a keyframe it
    /// can start from, asked for once its backlog has cleared.
    func sendVideo(_ frame: EncodedVideoFrame) {
        guard phase == .established, videoActive else { return }
        if isBackedUp || !hub.shows(frame.windowID, to: principal) {
            needsKeyframe = true
            // The one asked for is skipped too: another is asked once frames can be sent again.
            if frame.isKeyframe { keyframeAsked = false }
            return
        }
        if needsKeyframe, !frame.isKeyframe {
            if !keyframeAsked, mayAskKeyframe() {
                keyframeAsked = true
                hub.requestKeyframe()
            }
            return
        }
        var rects: [RFBEncodedRect] = []
        if frame.pixelWidth != framebufferWidth || frame.pixelHeight != framebufferHeight {
            guard let resize = resizeRect(width: frame.pixelWidth, height: frame.pixelHeight) else { return }
            rects.append(resize)
        }
        rects.append(frame.openH264Rect(resetContext: videoFresh ? true : nil))
        rects.append(contentsOf: pseudoRects())
        videoFresh = false
        needsKeyframe = false
        keyframeAsked = false
        updateRequested = false
        sendUpdate(rects)
    }

    /// Runs on `queue`. Send a status or name change, or a SetDesktopSize
    /// answer, without waiting for the next frame: at once to mirroir's page,
    /// otherwise on an open request.
    func sendPseudoNow() {
        guard phase == .established, isContinuous || updateRequested else { return }
        let rects = pseudoRects()
        guard !rects.isEmpty else { return }
        if !isContinuous { updateRequested = false }
        sendUpdate(rects)
    }

    /// The resize rectangle for a new framebuffer size, after which the client
    /// has that size; nil, with the client closed, when it cannot resize.
    private func resizeRect(width: Int, height: Int) -> RFBEncodedRect? {
        guard let rect = RFBPseudoRect.resize(for: capabilities, width: width, height: height) else {
            close(reason: "the window changed size and the client cannot follow a resize")
            return nil
        }
        framebufferWidth = width
        framebufferHeight = height
        baseline = nil
        fullRefreshRequested = true
        return rect
    }

    /// Pseudo-rectangles the client has not seen yet: a pending SetDesktopSize
    /// answer, a new desktop name, a new status.
    private func pseudoRects() -> [RFBEncodedRect] {
        var rects = pendingPseudo
        pendingPseudo = []
        let name = shownName
        if capabilities.desktopName, name != sentName {
            rects.append(RFBPseudoRect.desktopName(name))
            sentName = name
        }
        let status = shownStatus
        if capabilities.mirroirStatus, status != sentStatus, let rect = try? RFBPseudoRect.mirroirStatus(status) {
            rects.append(rect)
            sentStatus = status
        }
        return rects
    }

    private func sendUpdate(_ rects: [RFBEncodedRect]) {
        for message in RFBServerMessage.framebufferUpdates(rects) { send(message) }
    }
}
