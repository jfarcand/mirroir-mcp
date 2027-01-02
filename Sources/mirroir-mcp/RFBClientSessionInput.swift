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
// ABOUTME: The side of an RFB session that drives the phone: keys, pointer and pasted text, queued for the hub's input bridge.
// ABOUTME: A guest's session never gets here, and the one way into the queue refuses a guest again.

import CoreGraphics
import Foundation
import HelperLib

extension RFBClientSession {

    /// Queue `actions` for the phone, under what this session may do. Nothing for a guest.
    func sendInput(_ actions: [ViewerInputAction], frameWindowSize: CGSize? = nil) {
        guard principal.guest == nil else { return }
        hub.input.enqueue(actions, frameWindowSize: frameWindowSize, authority: principal.authority)
    }

    func keyEvent(keysym: UInt32, down: Bool) {
        guard let action = keys.handle(keysym: keysym, down: down) else { return }
        sendInput([Self.inputAction(for: action)])
    }

    func pointerEvent(mask: UInt8, x: Int, y: Int) {
        guard let geometry = hub.currentGeometry,
              geometry.matches(width: framebufferWidth, height: framebufferHeight) else {
            // The client points at a frame of a size the window no longer has.
            sendInput(pointer.reset())
            return
        }
        let point = geometry.mapping.windowPoint(pixelX: Double(x), pixelY: Double(y))
        let actions = pointer.handle(mask: mask, point: point, time: ProcessInfo.processInfo.systemUptime)
        sendInput(actions, frameWindowSize: geometry.windowSize)
    }

    /// The viewer action for a key action.
    static func inputAction(for action: RFBKeyAction) -> ViewerInputAction {
        switch action {
        case .type(let text):
            return .type(text)
        case .press(let key, let modifiers):
            let name: String
            switch key {
            case .character(let character): name = String(character)
            case .named(let named): name = named.rawValue
            }
            return .pressKey(key: name, modifiers: modifiers.map(\.rawValue))
        case .home: return .home
        case .appSwitcher: return .appSwitcher
        case .spotlight: return .spotlight
        case .resume: return .resume
        }
    }
}
