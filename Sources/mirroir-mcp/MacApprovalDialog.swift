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
// ABOUTME: Asks the owner in a system dialog whether an agent may open an app, with Don't Allow as the default button.
// ABOUTME: CFUserNotification draws it from another process, so it needs no app, no window and no run loop here.

import AppKit
import CoreFoundation
import Foundation
import HelperLib

/// The dialog mirroir shows by itself.
struct MacApprovalDialog: AppApprovalAsking {

    /// The buttons, by the response the system reports for each. Return presses the default one.
    private static let refuse = "Don't Allow"
    private static let allowOnce = "Allow Once"
    private static let allowSession = "Allow for This Session"

    /// The response bits that name the button pressed.
    private static let buttonMask: CFOptionFlags = 0x3

    /// How much longer than the dialog's own timeout its response is waited for.
    private static let responseSlack: CFTimeInterval = 1

    /// Lets the cancel hook, which runs on another thread, take the dialog down.
    private struct Shown: @unchecked Sendable {
        // @unchecked Sendable: CFUserNotificationCancel may be called from any thread.
        let dialog: CFUserNotification
    }

    func ask(_ question: AppApprovalQuestion, call: MCPCallControl) -> AppApprovalAnswer {
        var fields: [CFString: Any] = [
            kCFUserNotificationAlertHeaderKey: Self.title(question),
            kCFUserNotificationAlertMessageKey: Self.message(question),
            kCFUserNotificationDefaultButtonTitleKey: Self.refuse,
            kCFUserNotificationAlternateButtonTitleKey: Self.allowOnce,
            kCFUserNotificationOtherButtonTitleKey: Self.allowSession,
        ]
        // The system draws the dialog from a file. Without one it asks the same question, with no icon.
        let icon = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirroir-ask-\(UUID().uuidString).icns")
        defer { try? FileManager.default.removeItem(at: icon) }
        do {
            try ServeAppIcon.writeICNS(to: icon.path)
            fields[kCFUserNotificationIconURLKey] = icon as CFURL
        } catch {
            DebugLog.log("askApps", "dialog shown without its icon: \(error.localizedDescription)")
        }
        let timeout = CFTimeInterval(question.seconds)
        var error: Int32 = 0
        guard let dialog = CFUserNotificationCreate(
            nil, timeout, CFOptionFlags(kCFUserNotificationPlainAlertLevel), &error, fields as CFDictionary)
        else { return .notShown("macOS refused the dialog, error \(error)") }
        // The dialog takes no focus and makes no sound of its own, so it is easily missed.
        ApprovalSound.play()
        let shown = Shown(dialog: dialog)
        call.onCancel { CFUserNotificationCancel(shown.dialog) }
        var response: CFOptionFlags = 0
        guard CFUserNotificationReceiveResponse(dialog, timeout + Self.responseSlack, &response) == 0 else {
            CFUserNotificationCancel(dialog)
            return .unanswered
        }
        return Self.answer(response)
    }

    /// The answer a response stands for. Only the two Allow buttons allow.
    static func answer(_ response: CFOptionFlags) -> AppApprovalAnswer {
        switch response & buttonMask {
        case CFOptionFlags(kCFUserNotificationAlternateResponse): return .once
        case CFOptionFlags(kCFUserNotificationOtherResponse): return .session
        case CFOptionFlags(kCFUserNotificationDefaultResponse): return .refused
        default: return .unanswered
        }
    }

    static func title(_ question: AppApprovalQuestion) -> String {
        let who = question.client.map { "\u{201C}\($0)\u{201D}" } ?? "An agent on this Mac"
        return "\(who) wants to open \(question.app) on your iPhone."
    }

    static func message(_ question: AppApprovalQuestion) -> String {
        "\(question.app) is in your list of apps to ask about. "
            + "With no answer in \(question.seconds) seconds, it is not opened."
    }
}
