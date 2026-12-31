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
// ABOUTME: Shows each question of the ask socket in a window over everything, full-screen apps included, and sends its answer.
// ABOUTME: Clicks and keys another program posts are dropped there: an agent must not answer for the owner.

import AppKit
import HelperLib
import SwiftUI

/// The questions the menu bar app asks the owner, one at a time.
@MainActor
final class MenuBarAsk: NSObject, NSWindowDelegate {

    /// Between two tries at the socket: after an update, the app that ran before may still hold it.
    private static let retrySeconds: TimeInterval = 2

    private struct Shown {
        let request: AppAskRequest
        let until: Date
        let panel: MenuBarAskPanel
    }

    private let path: String
    private let present: (MenuBarAskPanel) -> Void
    private var listener: AppAskListener?
    private var retry: Timer?
    private var shown: Shown?

    /// - Parameter present: puts a question's window on the screen.
    init(path: String = AppAsk.path, present: @escaping (MenuBarAskPanel) -> Void = { $0.present() }) {
        self.path = path
        self.present = present
    }

    var panel: NSPanel? { shown?.panel }

    /// Listen for questions, trying again while another menu bar app does.
    func start() {
        // The main queue keeps their order: a question is never closed before it shows.
        let listener = AppAskListener(path: path, asked: { [weak self] request in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(request) } }
        }, ended: { [weak self] request in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.withdraw(request) } }
        })
        do {
            try listener.start()
            self.listener = listener
        } catch {
            DebugLog.log("menu", "ask socket: \(error.localizedDescription)")
            let timer = Timer(timeInterval: Self.retrySeconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.start() }
            }
            RunLoop.main.add(timer, forMode: .common)
            retry = timer
        }
    }

    func stop() {
        retry?.invalidate()
        listener?.stop()
        listener = nil
    }

    private func show(_ request: AppAskRequest) {
        // mirroir asks one question at a time, so this one is not from it.
        guard shown == nil else { return request.answer(.refused) }
        let panel = MenuBarAskPanel()
        let shown = Shown(request: request, until: Date().addingTimeInterval(TimeInterval(request.question.seconds)), panel: panel)
        self.shown = shown
        panel.delegate = self
        panel.onForeignInput = { [weak self] in self?.draw(shown, refusedOthers: true) }
        draw(shown, refusedOthers: false)
        present(panel)
    }

    private func draw(_ shown: Shown, refusedOthers: Bool) {
        let view = MenuBarAskView(question: shown.request.question, until: shown.until, refusedOthers: refusedOthers) {
            [weak self] in self?.answer($0)
        }
        if let host = shown.panel.contentView as? AskHostingView { return host.rootView = view }
        shown.panel.contentView = AskHostingView(rootView: view)
    }

    private func answer(_ answer: AppAsk.Answer) {
        guard let shown else { return }
        self.shown = nil
        shown.request.answer(answer)
        shown.panel.close()
    }

    private func withdraw(_ request: AppAskRequest) {
        guard let shown, shown.request === request else { return }
        self.shown = nil
        shown.panel.close()
    }

    /// Closed by the owner, not by an answer.
    func windowWillClose(_ notification: Notification) { answer(.refused) }
}

/// The question's view: its first click counts, though the window does not take the keyboard when it shows.
private final class AskHostingView: NSHostingView<MenuBarAskView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The question's window. It stays over every Space and app without taking the keyboard from the one in use, so
/// what the owner is typing never lands on it.
final class MenuBarAskPanel: NSPanel {

    /// Input this soon after the window shows was meant for what it covers.
    static let settleSeconds: TimeInterval = 0.6

    /// Called when input from another program was dropped.
    var onForeignInput: (() -> Void)?
    private var shownAt = ProcessInfo.processInfo.systemUptime

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: MenuBarAskView.size),
                   styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "mirroir"
        appearance = NSAppearance(named: .darkAqua)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    /// Show the window in the middle of the screen in use, with a sound.
    func present() {
        if let area = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2))
        }
        shownAt = ProcessInfo.processInfo.systemUptime
        orderFrontRegardless()
        // It does not take the keyboard, so the owner's eyes may be elsewhere.
        ApprovalSound.play()
    }

    enum Verdict: Equatable { case pass, tooSoon, foreign }

    /// What happens to an input event `source` posted at `time`; hardware's comes from process 0.
    static func verdict(source: Int64, time: TimeInterval, shownAt: TimeInterval) -> Verdict {
        guard source == 0 else { return .foreign }
        return time < shownAt + settleSeconds ? .tooSoon : .pass
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .keyDown, .keyUp:
            let source = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0
            switch Self.verdict(source: source, time: event.timestamp, shownAt: shownAt) {
            case .pass: super.sendEvent(event)
            case .tooSoon: return
            case .foreign: onForeignInput?()
            }
        default: super.sendEvent(event)
        }
    }
}
