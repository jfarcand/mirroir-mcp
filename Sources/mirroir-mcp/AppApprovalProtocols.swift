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
// ABOUTME: The boundary through which the phone's owner is asked, on the Mac, whether an agent may open an app, or a browser watch.
// ABOUTME: Every way it can end without a click on Allow is a refusal, so a caller cannot mistake silence for a yes.

import HelperLib

/// What the owner is asked.
struct AppApprovalQuestion: Equatable, Sendable {
    /// The app, spelled as the owner spelled it in `askApps`, never as the agent did.
    let app: String
    /// What the agent's program calls itself, or nil when it gave no name. Its own claim: nothing verifies it.
    let client: String?
    /// How long the question stays before it counts as refused.
    let seconds: Int
}

/// How a question ended.
enum AppApprovalAnswer: Equatable, Sendable {
    /// This one tool call may open the app.
    case once
    /// The agent may open the app until its session ends.
    case session
    /// The owner said no.
    case refused
    /// Nobody answered in time, or the call was cancelled and the question withdrawn.
    case unanswered
    /// The question could not be shown, for this reason.
    case notShown(String)
}

/// Asks the owner a question on the Mac's screen.
protocol AppApprovalAsking: Sendable {
    /// Show `question` and wait for its answer. Withdrawn when `call` is cancelled.
    func ask(_ question: AppApprovalQuestion, call: MCPCallControl) -> AppApprovalAnswer
}

/// What the owner is asked when a browser wants the live viewer.
struct ViewerApprovalQuestion: Equatable, Sendable {
    /// Shown on the page and in the question, so the owner allows the browser they are looking at.
    let number: String
    /// How long the question stays before it counts as unanswered.
    let seconds: Int
}

/// How that question ended.
enum ViewerApprovalAnswer: Equatable, Sendable {
    case allowed
    case refused
    /// Nobody answered in time.
    case unanswered
    /// The page closed first.
    case withdrawn
    /// The question could not be shown, for this reason.
    case notShown(String)
}

/// Asks the owner, on the Mac's screen, whether a browser may watch and control the iPhone.
protocol ViewerApprovalAsking: Sendable {
    /// Show `question` and wait for its answer. Withdrawn when `call` is cancelled.
    func ask(_ question: ViewerApprovalQuestion, call: MCPCallControl) -> ViewerApprovalAnswer
}
