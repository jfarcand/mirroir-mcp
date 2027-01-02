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
// ABOUTME: The windows that show a code: to let one guest in, and to sign a browser in as the owner.
// ABOUTME: The code is drawn in one state only. What follows it has no button that ends or refuses where Refuse was.

import HelperLib
import SwiftUI

/// Who opened the link, the mark to ask for, and the code to read out.
struct MenuBarLetInView: View {
    static let size = CGSize(width: 600, height: 500)
    private static let stepWidth: CGFloat = 170

    @ObservedObject var sharing: MenuBarSharing
    let newLink: (ShareID) -> Void
    let close: () -> Void

    private var clock: SharingText.Clock { SharingText.Clock(now: Date()) }

    var body: some View {
        if let letIn = sharing.letIn {
            MenuBarPage(size: Self.size) { content(letIn) } footer: { footer(letIn) }
        }
    }

    @ViewBuilder
    private func content(_ letIn: MenuBarSharing.LetIn) -> some View {
        let name = letIn.name
        switch letIn.state {
        case .asking: MenuBarNote("Asking mirroir who opened \(name)'s link.")
        case .waiting(let code): waiting(code, letIn)
        case .letIn:
            MenuBarTitle("\(name) can watch")
            Text("\(letIn.share.map { "Until \(clock.text($0.endsAt)), in" } ?? "In") the browser that typed your code.")
            MenuBarNote("The mirroir menu shows who is watching, and you can end it there at any time.")
        case .twoBrowsers(let browsers):
            MenuBarTitle("Two browsers opened \(name)'s link")
            Text("Somebody else may have it. Neither was let in, and the link is cancelled.")
            MenuBarPairs(browsers.enumerated().map { index, browser in
                ("\(index + 1). \(MenuBarSharingText.begins(clock.text(browser.since)))",
                 "\(MenuBarSharingText.printable(browser.browser)), from \(MenuBarSharingText.printable(browser.address))")
            })
            MenuBarNote("Browser and address as reported. " + stays(name))
        case .tooManyWrongCodes:
            MenuBarTitle("Too many wrong codes")
            Text("Nobody was let in, and the link is cancelled.")
            MenuBarNote(stays(name))
        case .refused:
            MenuBarTitle("Refused")
            Text("Nobody was let in, and the link is cancelled.")
            MenuBarNote(stays(name))
        case .requestOver:
            MenuBarTitle("This request is over")
            Text("Ask \(name) to open the link again and press Continue.")
        case .shareOver:
            MenuBarTitle("\(name)'s share has ended")
            Text("Nobody can be let in any more.")
        case .noAnswer:
            MenuBarTitle("No code can be shown")
            Text("mirroir stopped answering. Close this window, then open it again from the mirroir menu.")
        }
    }

    private func stays(_ name: String) -> String { "\(name)'s share stays. Call \(name), then send a new link." }

    @ViewBuilder
    private func waiting(_ code: ShownGuestCode, _ letIn: MenuBarSharing.LetIn) -> some View {
        let name = letIn.name
        MenuBarTitle("Is this \(name)?")
        MenuBarPairs([("Browser", MenuBarSharingText.asReported(code.waiting.browser)),
                      ("Asked from", MenuBarSharingText.asReported(code.waiting.address))]
            + (letIn.share.map { [("Can watch until", MenuBarSharingText.begins(clock.text($0.endsAt)))] } ?? [])
            + (code.wrongCodes > 0 ? [("Wrong codes", "\(code.wrongCodes). Ask for the mark again.")] : []))
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 14) {
            step("1. On a call, ask \(name) which mark their page shows. It must be this one:", code.mark)
            step("2. Then read them this code. Once they type it, they are in, and this window says so:", code.code)
        }
        MenuBarNote("Another mark means somebody else has the link: refuse, and read them nothing.", color: MenuBarStyle.warning)
        MenuBarNote("Keep this window open until then. If you close it, the code stops working and \(name) keeps waiting.")
    }

    private func step(_ text: String, _ value: String) -> some View {
        GridRow {
            Text(text).fixedSize(horizontal: false, vertical: true)
            MenuBarCode(value, size: 26).frame(width: Self.stepWidth)
        }
    }

    @ViewBuilder
    private func footer(_ letIn: MenuBarSharing.LetIn) -> some View {
        switch letIn.state {
        case .waiting(let code):
            // The request drawn, whoever waits by the time of the click.
            Button("Refuse and cancel the link") { sharing.refuse(code.waiting.id) }.buttonStyle(MenuBarButton())
            failure
            Spacer()
            Button(MenuBarText.notNow, action: close).buttonStyle(MenuBarButton())
        case .twoBrowsers, .tooManyWrongCodes, .refused:
            Spacer()
            Button("Close", action: close).buttonStyle(MenuBarButton())
            Button(MenuBarSharingText.newLink) { newLink(letIn.id) }.buttonStyle(MenuBarButton(primary: true))
        case .asking, .letIn, .requestOver, .shareOver, .noAnswer:
            failure
            Spacer()
            Button(MenuBarText.done, action: close).buttonStyle(MenuBarButton(primary: true))
        }
    }

    @ViewBuilder private var failure: some View {
        if let failure = sharing.facts.failure { MenuBarNote(failure, color: MenuBarStyle.warning) }
    }
}

/// The code that signs a browser in as the owner, and how to tell that it is the owner's.
struct MenuBarSignInView: View {
    static let size = CGSize(width: 600, height: 560)

    @ObservedObject var sharing: MenuBarSharing
    let copy: (String) -> Void
    let close: () -> Void

    var body: some View {
        if let signIn = sharing.signIn {
            MenuBarPage(size: Self.size) { content(signIn.state) } footer: { footer(signIn.state) }
        }
    }

    @ViewBuilder
    private func content(_ state: MenuBarSharingModel.SignIn) -> some View {
        switch state {
        case .asking: MenuBarNote("Asking mirroir which browser it is.")
        case .waiting(let one, let others):
            MenuBarTitle("Did you just press Sign in?")
            MenuBarPairs([("Browser", MenuBarSharingText.asReported(one.waiting.browser)),
                          ("Asked from", MenuBarSharingText.asReported(one.waiting.address))])
            if let page = sharing.facts.view?.page {
                Text("Check that the browser's address bar shows exactly this:")
                MenuBarCode(page, size: 13)
            }
            Text("If it does, type this code there:")
            MenuBarCode(one.code, size: 32)
            MenuBarNote("That browser can then see who watches, and end it, from anywhere. It cannot share the iPhone.")
            MenuBarNote("Another address, or not you? Refuse. Never give this code to anyone, a guest included.",
                        color: MenuBarStyle.warning)
            if others > 0 { MenuBarNote("\(others) more \(others == 1 ? "asks" : "ask"). Refuse this one to see the next.") }
        case .signedIn(let browser):
            MenuBarTitle("Signed in as you")
            MenuBarNote("\(MenuBarSharingText.asReported(browser)). Your browsers, in the Sharing window, can sign it out.",
                        color: MenuBarStyle.text)
        case .over:
            MenuBarTitle("This request is over")
            Text("It was refused, or waited too long. Its code no longer works.")
        case .noAnswer:
            MenuBarTitle("No code can be shown")
            Text("mirroir stopped answering. Close this window, then open it again from the mirroir menu.")
        }
    }

    @ViewBuilder
    private func footer(_ state: MenuBarSharingModel.SignIn) -> some View {
        switch state {
        case .waiting(let one, _):
            if let failure = sharing.facts.failure { MenuBarNote(failure, color: MenuBarStyle.warning) }
            Spacer()
            Button("Refuse") { sharing.refuseSignIn(one.waiting.id) }.buttonStyle(MenuBarButton())
            Button("Copy the code") { copy(one.code) }.buttonStyle(MenuBarButton(primary: true))
        case .over(let others) where others > 0:
            // Away from where Refuse was.
            Button("Show the next one") { sharing.showNextSignIn() }.buttonStyle(MenuBarButton())
            Spacer()
            Button(MenuBarText.done, action: close).buttonStyle(MenuBarButton(primary: true))
        case .asking, .signedIn, .over, .noAnswer:
            Spacer()
            Button(MenuBarText.done, action: close).buttonStyle(MenuBarButton(primary: true))
        }
    }
}
