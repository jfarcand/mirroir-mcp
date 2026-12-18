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
// ABOUTME: Live MirroringSystemProbing: Launch Services, Accessibility and CGWindowList read per call.
// ABOUTME: Holds no state, so geometry, state and PID follow rotations, resizes and restarts.

import AppKit
import ApplicationServices
import CoreGraphics
import HelperLib
import ImageIO

/// Reads the iPhone Mirroring process and window from the live system.
///
/// Nothing is cached: the process comes from Launch Services through
/// `RunningAppLocator` (never NSWorkspace's snapshot, which freezes in the
/// server), and each window read is a fresh AX or window-server query.
struct LiveMirroringProbe: MirroringSystemProbing {

    /// Depth bound for the hosting-view snapshot. The paused overlay's controls
    /// sit a few levels below the hosting view; the live surface has no children.
    static let maxHostingViewDepth = 8

    /// How long `open -g -b` may take to hand the launch to Launch Services.
    static let openTimeoutSeconds = 30

    func processID(bundleID: String) -> pid_t? {
        RunningAppLocator.byBundleID(bundleID)?.processIdentifier
    }

    func mainWindow(pid: pid_t) -> MirroringAXWindow? {
        guard let window = Self.axMainWindow(pid: pid) else { return nil }
        let frame = WindowListHelper.geometryFromAXElement(window).map {
            CGRect(origin: $0.position, size: $0.size)
        }
        let kids = Self.children(of: window)
        let hosting = kids.first.map { Self.snapshot($0, depth: 0) }
        let sheets = kids
            .filter { Self.stringAttribute($0, kAXRoleAttribute) == kAXSheetRole as String }
            .map { Self.snapshot($0, depth: 0) }
        return MirroringAXWindow(
            title: Self.stringAttribute(window, kAXTitleAttribute),
            frame: frame, hostingView: hosting, sheets: sheets,
            isWindow: Self.stringAttribute(window, kAXRoleAttribute) == kAXWindowRole as String)
    }

    func windowList() -> [WindowListEntry] {
        WindowListHelper.windowEntries()
    }

    /// The key the login session's description holds while the screen is locked.
    static let screenLockedKey = "CGSSessionScreenIsLocked"

    func isMacScreenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session[Self.screenLockedKey] as? Bool ?? false
    }

    /// Asked of a freshly made record: one kept from earlier would still hold
    /// what was true when it was made (see `RunningAppLocator`).
    func isAppHidden(pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
    }

    func hasMinimizedWindow(pid: pid_t) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return false }
        return windows.contains { window in
            var minimized: CFTypeRef?
            return AXUIElementCopyAttributeValue(
                window, kAXMinimizedAttribute as CFString, &minimized) == .success
                && (minimized as? Bool) == true
        }
    }

    func pressResumeControl(pid: pid_t) -> Bool {
        guard let window = Self.axMainWindow(pid: pid),
              let hostingView = Self.children(of: window).first else { return false }
        for kid in Self.children(of: hostingView)
        where Self.stringAttribute(kid, kAXRoleAttribute) == kAXButtonRole as String {
            let label = Self.label(of: kid)
            guard MirroringWindowResolver.isResumeControl(label: label) else {
                DebugLog.log("resume", "skipping overlay button '\(label ?? "")' — not a resume control")
                continue
            }
            return AXUIElementPerformAction(kid, kAXPressAction as CFString) == .success
        }
        return false
    }

    func raiseMainWindow(pid: pid_t) -> Bool {
        WindowListHelper.raiseMainWindow(pid: pid)
    }

    /// `open -g -b`: Launch Services starts the app hidden behind the front
    /// app, which keeps the focus.
    func quit(pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.terminate() ?? false
    }

    func launchInBackground(bundleID: String) -> Bool {
        let outcome = ChildProcess.run(executable: URL(fileURLWithPath: "/usr/bin/open"),
                                       arguments: ["-g", "-b", bundleID],
                                       timeoutSeconds: Self.openTimeoutSeconds)
        guard case .exited(let status, _, let errors) = outcome else {
            DebugLog.log("launch", "open -g -b \(bundleID) did not finish: \(outcome)")
            return false
        }
        if status != 0 {
            DebugLog.log("launch", "open -g -b \(bundleID) exited \(status): \(String(decoding: errors, as: UTF8.self))")
        }
        return status == 0
    }

    func frameIsBlank(windowID: CGWindowID) -> Bool {
        // The capture's provider is made for this one call and keeps nothing
        // between captures, so the window frame it would compare is not needed.
        guard windowID != 0,
              case .captured(let data) = ScreenCaptureKitShot.capture(windowID: windowID, windowFrame: .zero)
        else { return true }
        return BlankFrameDetector.isBlank(pngData: data)
    }

    func frameText(window: WindowInfo) -> [TapPoint]? {
        guard window.windowID != 0,
              case .captured(let data) = ScreenCaptureKitShot.capture(
                windowID: window.windowID, windowFrame: CGRect(origin: window.position, size: window.size)),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        if BlankFrameDetector.isBlank(image) { return [] }
        do {
            // Text only, through the same bounded reads as every other one.
            let lines = try AppleVisionTextRecognizer().recognizeText(
                in: image, windowSize: window.size, contentBounds: ContentBoundsDetector.detect(image: image))
            return lines.map { line in
                TapPoint(text: line.text, tapX: line.tapX, tapY: (line.textTopY + line.textBottomY) / 2,
                         confidence: line.confidence)
            }
        } catch {
            DebugLog.persist("state", "the frame of window \(window.windowID) could not be read: \(error)")
            return nil
        }
    }

    func dismissControlPoint(pid: pid_t) -> CGPoint? {
        guard let window = Self.axMainWindow(pid: pid),
              let button = Self.dismissButton(under: window, depth: 0),
              let geom = WindowListHelper.geometryFromAXElement(button) else { return nil }
        return CGPoint(x: geom.position.x + geom.size.width / 2,
                       y: geom.position.y + geom.size.height / 2)
    }

    /// The app's mirroring window. iPhone Mirroring does not always list its
    /// window in `AXWindows`, so `AXMainWindow` is asked first. When the main
    /// window is one of the app's own accessory windows (its Settings window,
    /// open beside the mirror), the mirroring window is looked up in
    /// `AXWindows` instead: an accessory window's text is not an
    /// interruption. Nil when only accessory windows are found.
    static func axMainWindow(pid: pid_t) -> AXUIElement? {
        let appRef = AXUIElementCreateApplication(pid)
        var candidates: [AXUIElement] = []
        if let main = element(attribute: kAXMainWindowAttribute, of: appRef) { candidates.append(main) }
        var windowsValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute as CFString, &windowsValue) == .success,
           let windows = windowsValue as? [AXUIElement] {
            candidates += windows
        }
        let identifiers = candidates.map { stringAttribute($0, kAXIdentifierAttribute) }
        return MirroringWindowResolver.mirrorWindowIndex(identifiers: identifiers).map { candidates[$0] }
    }

    /// The AX element `attribute` of `element` holds, or nil.
    private static func element(attribute: String, of element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        // Safe cast: the CFTypeID check above confirms the type.
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    /// Children of an AX element, or empty when it has none.
    static func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        return value as? [AXUIElement] ?? []
    }

    /// The element's title, or its description when it has no title.
    static func label(of element: AXUIElement) -> String? {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let text = stringAttribute(element, attribute),
               !text.trimmingCharacters(in: .whitespaces).isEmpty {
                return text
            }
        }
        return nil
    }

    // MARK: - Private

    /// Depth-bounded search for a labeled AXButton that names a known resume
    /// or dismiss action. The connected mirroring surface is opaque with no
    /// AX children, so a button is found only when an interruption overlay shows.
    private static func dismissButton(under element: AXUIElement, depth: Int) -> AXUIElement? {
        if depth > maxHostingViewDepth { return nil }
        if stringAttribute(element, kAXRoleAttribute) == kAXButtonRole as String,
           let label = label(of: element),
           MirroringWindowResolver.isResumeControl(label: label) {
            return element
        }
        for kid in children(of: element) {
            if let found = dismissButton(under: kid, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func snapshot(_ element: AXUIElement, depth: Int) -> AXNodeSnapshot {
        let kids = depth < maxHostingViewDepth
            ? children(of: element).map { snapshot($0, depth: depth + 1) }
            : []
        // Static text carries its words in AXValue rather than a title.
        return AXNodeSnapshot(
            role: stringAttribute(element, kAXRoleAttribute),
            subrole: stringAttribute(element, kAXSubroleAttribute),
            identifier: stringAttribute(element, kAXIdentifierAttribute),
            label: label(of: element) ?? stringAttribute(element, kAXValueAttribute),
            children: kids)
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value as? String
    }
}
