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
// ABOUTME: The window that asks the owner whether an app on this Mac may open an app of the iPhone, and its countdown.
// ABOUTME: Drawing only; what may click its buttons is the panel's to decide.

import SwiftUI

/// Whether the owner lets an iPhone app open.
struct MenuBarAskView: View {
    static let size = CGSize(width: 560, height: 352)

    let question: AppAsk.Question
    let until: Date
    /// Whether another program tried to answer.
    let refusedOthers: Bool
    let answer: (AppAsk.Answer) -> Void

    private var asker: String { question.client.map { "“\($0)”, on this Mac" } ?? "An app on this Mac that gave no name" }
    private var session: String { question.client.map { "Until this “\($0)” session ends." } ?? "Until its session ends." }

    var body: some View {
        MenuBarPage(size: Self.size) {
            MenuBarTitle("Open \(question.app) on your iPhone?")
            Text("You asked mirroir to check with you before an app opens it.")
            MenuBarPairs([("Asked by", asker), ("Allow once", "This opening only. The next one asks again."),
                          ("Allow for now", session)])
            MenuBarNote("The app chose its name, and mirroir cannot check it. Nothing touches the iPhone while you decide.")
            if refusedOthers {
                MenuBarNote("Another program tried to answer. Only this Mac's own mouse and keyboard can.",
                            color: MenuBarStyle.warning)
            }
        } footer: {
            TimelineView(.periodic(from: .now, by: 1)) { time in
                Text("\(max(0, Int(until.timeIntervalSince(time.date).rounded(.up)))) s to answer")
                    .font(.system(size: 12)).monospacedDigit().foregroundStyle(MenuBarStyle.muted)
            }
            Spacer(minLength: 0)
            Button("Refuse") { answer(.refused) }.buttonStyle(MenuBarButton()).keyboardShortcut(.cancelAction)
            Button("Allow for now") { answer(.session) }.buttonStyle(MenuBarButton())
            Button("Allow once") { answer(.once) }.buttonStyle(MenuBarButton(primary: true))
        }
    }
}
