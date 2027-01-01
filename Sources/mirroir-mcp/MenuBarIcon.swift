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
// ABOUTME: Draws the menu bar icon: the robot's face as a template image, changed in shape for each state.
// ABOUTME: Shape, not only colour, tells the states apart; the badge of a request or a problem keeps its colour.

import AppKit

/// The menu bar icon of each state.
enum MenuBarIcon {

    static let side: CGFloat = 20
    private static let stroke: CGFloat = 1.6
    private static let offAlpha: CGFloat = 0.45

    /// The icon for `state`. `isDark` is the menu bar's, for the states whose badge has a colour:
    /// macOS tints a template image itself, and would tint the badge with it. The sign of a release
    /// that is ready (`hasUpdate`) has no colour, and gives way to those badges.
    static func image(_ state: MenuBarIconState, hasUpdate: Bool = false, isDark: Bool) -> NSImage {
        let hasBadge = state == .request || state == .problem
        let hasSign = hasUpdate && !hasBadge
        let ink: NSColor = hasBadge && isDark ? .white : .black
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            draw(state, ink: ink.withAlphaComponent(state == .off ? offAlpha : 1))
            if hasSign { drawUpdate() }
            return true
        }
        image.isTemplate = !hasBadge
        image.accessibilityDescription = description(state) + (hasSign ? ", an update is ready" : "")
        return image
    }

    static func description(_ state: MenuBarIconState) -> String {
        switch state {
        case .on: return "mirroir, relay on"
        case .paused: return "mirroir, control paused"
        case .off: return "mirroir, relay off"
        case .request: return "mirroir, waiting for you"
        case .problem: return "mirroir, a problem to look at"
        }
    }

    private static func draw(_ state: MenuBarIconState, ink: NSColor) {
        ink.set()
        let lines = NSBezierPath()
        lines.lineWidth = stroke
        lines.lineCapStyle = .round
        line(lines, 10, 2.6, 10, 5)
        line(lines, 7.6, 2.6, 12.4, 2.6)
        line(lines, 1.4, 9.8, 1.4, 11.4)
        line(lines, 18.6, 9.8, 18.6, 11.4)
        lines.append(NSBezierPath(roundedRect: NSRect(x: 3.4, y: 5.2, width: 13.2, height: 10.4),
                                  xRadius: 3.4, yRadius: 3.4))
        if state == .paused {
            line(lines, 8.2, 8.4, 8.2, 12.4)
            line(lines, 11.8, 8.4, 11.8, 12.4)
        } else {
            lines.move(to: NSPoint(x: 7.6, y: 12.6))
            lines.curve(to: NSPoint(x: 12.4, y: 12.6), controlPoint1: NSPoint(x: 9.2, y: 13.5),
                        controlPoint2: NSPoint(x: 10.8, y: 13.5))
            dot(7.4, 9.6, 1.1).fill()
            dot(12.6, 9.6, 1.1).fill()
        }
        if state == .off { line(lines, 3, 17.4, 17, 3.4) }
        lines.stroke()
        if state == .request {
            NSColor.systemGreen.set()
            dot(16.2, 4.6, 3.4).fill()
        }
        if state == .problem { drawWarning() }
    }

    /// A disc with an arrow cut out of it, apart from the face by a clear ring.
    private static func drawUpdate() {
        guard let context = NSGraphicsContext.current else { return }
        let (x, y): (CGFloat, CGFloat) = (16.2, 3.8)
        context.compositingOperation = .clear
        dot(x, y, 4.7).fill()
        context.compositingOperation = .sourceOver
        NSColor.black.set()
        dot(x, y, 3.7).fill()
        context.compositingOperation = .clear
        let arrow = NSBezierPath()
        arrow.lineWidth = 1.1
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        line(arrow, x, y - 1.9, x, y + 1.8)
        arrow.move(to: NSPoint(x: x - 1.6, y: y + 0.3))
        arrow.line(to: NSPoint(x: x, y: y + 1.9))
        arrow.line(to: NSPoint(x: x + 1.6, y: y + 0.3))
        arrow.stroke()
        context.compositingOperation = .sourceOver
    }

    private static func drawWarning() {
        NSColor.systemYellow.set()
        let sign = NSBezierPath()
        sign.move(to: NSPoint(x: 15.8, y: 0.8))
        sign.line(to: NSPoint(x: 19.8, y: 7.8))
        sign.line(to: NSPoint(x: 11.8, y: 7.8))
        sign.close()
        sign.fill()
        NSColor.black.set()
        let mark = NSBezierPath()
        mark.lineWidth = 1.2
        mark.lineCapStyle = .round
        line(mark, 15.8, 3.4, 15.8, 5.4)
        mark.stroke()
        dot(15.8, 6.7, 0.65).fill()
    }

    private static func line(_ path: NSBezierPath, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
        path.move(to: NSPoint(x: x1, y: y1))
        path.line(to: NSPoint(x: x2, y: y2))
    }

    private static func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }
}
