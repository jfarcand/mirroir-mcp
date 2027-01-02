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
// ABOUTME: Opens and closes mirroir.app's sharing windows, and carries out what the menu asks of sharing.
// ABOUTME: A code's window is one at a time, and closing it in any way stops its code.

import AppKit
import HelperLib
import SwiftUI

@MainActor
final class MenuBarSharingWindows: NSObject, NSWindowDelegate {

    /// What is done by the app that owns these windows.
    struct Actions {
        let copy: (String) -> Void
        let turnOnRelay: () -> Void
        /// Ask the owner; true for the button named.
        let confirm: (_ question: String, _ text: String, _ button: String) -> Bool
    }

    private let session: MenuBarSession
    private let actions: Actions
    private var sharing: MenuBarSharing { session.sharing }
    private var shareWindow: NSWindow?
    private var codeWindow: NSWindow?
    private var guestsWindow: NSWindow?

    init(session: MenuBarSession, actions: Actions) {
        self.session = session
        self.actions = actions
        super.init()
        session.sharing.onPageDone = { [weak self] in self?.shareWindow?.close() }
    }

    func perform(_ action: MenuBarSharingAction) {
        switch action {
        case .share: openPage(firstPage(), title: MenuBarSharingText.shareWindow)
        case .manage(let id): openGuests(id)
        case .moreTime(let id):
            guard let share = sharing.share(id) else { return openGuests(id) }
            openPage(.moreTime(share), title: MenuBarSharingText.moreTimeWindow(share.name))
        case .newLink(let id):
            guard let share = sharing.share(id) else { return openGuests(id) }
            openPage(.newLink(share), title: MenuBarSharingText.newLinkWindow(share.name))
        case .letIn(let id): openLetIn(id)
        case .end(let id): sharing.end(id)
        case .stopAll: later { self.stopAll() }
        case .showSignIn: openSignIn()
        case .showFolder: NSWorkspace.shared.open(URL(fileURLWithPath: session.system.console.sharing))
        case .dismiss: sharing.dismiss()
        }
    }

    /// The form, or what keeps a guest from reaching this Mac.
    private func firstPage() -> MenuBarSharing.Page {
        MenuBarSharingModel.firstPage(session.facts)
    }

    /// From the run loop: a question that runs inside a view's action would stop its updates.
    private func later(_ work: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated(work) }
    }

    private func stopAll() {
        let text = MenuBarSharingText.stopText(sharing.facts.view?.list)
        guard actions.confirm(MenuBarSharingText.stopQuestion, text, MenuBarSharingText.stopButton) else { return }
        sharing.end(nil)
        // Its page named people who can no longer watch.
        if case .relayOff = sharing.page { sharing.show(.relayOff([])) }
    }

    // MARK: - The windows

    private func openPage(_ page: MenuBarSharing.Page, title: String) {
        sharing.show(page)
        let size = MenuBarShareView.size(of: page)
        let view = MenuBarShareView(
            size: size, sharing: sharing, copy: actions.copy,
            turnOnRelay: { [weak self] in
                self?.shareWindow?.close()
                self?.later { self?.actions.turnOnRelay() }
            },
            stopAll: { [weak self] in self?.perform(.stopAll) }, close: { [weak self] in self?.shareWindow?.close() })
        shareWindow = MenuBarWindow.show(view, title: title, in: shareWindow, size: size, delegate: self)
    }

    private func openLetIn(_ id: ShareID) {
        sharing.openLetIn(id)
        // It ended since the menu was drawn: its page says so.
        guard let letIn = sharing.letIn else { return openGuests(id) }
        let view = MenuBarLetInView(sharing: sharing, newLink: { [weak self] id in
            self?.codeWindow?.close()
            self?.perform(.newLink(id))
        }, close: { [weak self] in self?.codeWindow?.close() })
        codeWindow = MenuBarWindow.show(view, title: MenuBarSharingText.letInWindow(letIn.name), in: codeWindow,
                                        size: MenuBarLetInView.size, delegate: self)
    }

    private func openSignIn() {
        sharing.openSignIn()
        guard sharing.signIn != nil else { return }
        let view = MenuBarSignInView(sharing: sharing, copy: actions.copy, close: { [weak self] in self?.codeWindow?.close() })
        codeWindow = MenuBarWindow.show(view, title: MenuBarSharingText.signInWindow, in: codeWindow,
                                        size: MenuBarSignInView.size, delegate: self)
    }

    private func openGuests(_ id: ShareID?) {
        sharing.dismiss()
        let view = MenuBarGuestsView(sharing: sharing, selected: id.map { .share($0) } ?? MenuBarGuestsView.first(in: sharing.facts),
                                     perform: { [weak self] in self?.perform($0) })
        guestsWindow = MenuBarWindow.show(view, title: MenuBarSharingText.manageWindow, in: guestsWindow,
                                          size: MenuBarGuestsView.size, delegate: self)
    }

    func windowWillClose(_ notification: Notification) {
        let window = notification.object as? NSWindow
        if window === codeWindow { sharing.closeCodes() }
        if window === shareWindow { sharing.show(nil) }
        if window === guestsWindow { sharing.followActivity(of: nil) }
    }
}

/// Every window of the app.
@MainActor
enum MenuBarWindow {
    static func show(_ view: some View, title: String, in existing: NSWindow?, size: CGSize, delegate: NSWindowDelegate) -> NSWindow {
        let window = existing ?? NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = delegate
        window.title = title
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSHostingView(rootView: view)
        window.setContentSize(size)
        if existing?.isVisible != true { window.center() }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return window
    }
}
