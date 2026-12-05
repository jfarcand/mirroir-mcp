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
// ABOUTME: The one writer of SKILL.md step prose: a step's type and value become a numbered sentence.
// ABOUTME: Used by `migrate`, run_steps drafts and generate_skill's explored walks.

import Foundation

/// Formats steps into the natural-language markdown a SKILL.md's `## Steps` holds.
/// `RawStep` trees become numbered lists; one step becomes one sentence.
enum StepProseFormatter {

    /// Convert a list of RawSteps to numbered markdown lines.
    static func convertSteps(_ steps: [RawStep], startNumber: Int, indent: Int) -> [String] {
        var lines: [String] = []
        var number = startNumber
        let prefix = String(repeating: " ", count: indent)

        for step in steps {
            switch step {
            case .simple(let key, let value):
                let text = formatSimpleStep(key: key, value: value)
                lines.append("\(prefix)\(number). \(text)")
                number += 1

            case .condition(let ifVisible, let thenSteps, let elseSteps):
                lines.append("\(prefix)\(number). If \"\(ifVisible)\" is visible:")
                let thenLines = convertSteps(thenSteps, startNumber: 1, indent: indent + 3)
                lines.append(contentsOf: thenLines)
                if !elseSteps.isEmpty {
                    lines.append("\(prefix)   Otherwise:")
                    let elseLines = convertSteps(elseSteps, startNumber: 1, indent: indent + 3)
                    lines.append(contentsOf: elseLines)
                }
                number += 1

            case .repeat(let whileVisible, let maxCount, let innerSteps):
                lines.append("\(prefix)\(number). Repeat while \"\(whileVisible)\" is visible (max \(maxCount)):")
                let innerLines = convertSteps(innerSteps, startNumber: 1, indent: indent + 3)
                lines.append(contentsOf: innerLines)
                number += 1
            }
        }

        return lines
    }

    /// Format a simple step into natural-language markdown. A step kind with
    /// no sentence of its own, and a type that is no step kind, is kept as written.
    static func formatSimpleStep(key: String, value: String) -> String {
        guard let kind = SkillStepKind(typeKey: key) else {
            // AI-only notes read as prose; any other type is preserved as-is.
            return key == "remember" ? "Remember: \(value)" : asWritten(key: key, value: value)
        }
        switch kind {
        case .launch:
            return "Launch **\(value)**"
        case .tap:
            return "Tap \"\(value)\""
        case .type:
            return "Type \"\(value)\""
        case .waitFor:
            return "Wait for \"\(value)\" to appear"
        case .assertVisible:
            return "Verify \"\(value)\" is visible"
        case .assertNotVisible:
            return "Verify \"\(value)\" is NOT visible"
        case .screenshot:
            return "Screenshot: \"\(value)\""
        case .pressKey:
            return formatPressKey(value)
        case .home:
            return "Press Home"
        case .openURL:
            return "Open URL: \(value)"
        case .shake:
            return "Shake the device"
        case .clearField:
            return "Clear the text field"
        case .scrollTo:
            return "Scroll until \"\(value)\" is visible"
        case .resetApp:
            return "Force-quit **\(value)**"
        case .setNetwork:
            return formatNetworkMode(value)
        case .switchTarget:
            return "Switch to target \"\(value)\""
        case .measure:
            return formatMeasure(value)
        case .condition, .repeatUntil:
            return formatControlFlow(key: key, value: value)
        case .swipe, .longPress, .drag, .scene, .expectChange:
            return asWritten(key: key, value: value)
        }
    }

    /// A step kept as written: `key: "value"`, or the bare key when it has no value.
    private static func asWritten(key: String, value: String) -> String {
        value.isEmpty ? key : "\(key): \"\(value)\""
    }

    /// Format a one-line condition or repeat (`visible "X" -> tap: X`) as one
    /// sentence; any other value is free text, written as any other step is.
    static func formatControlFlow(key: String, value: String) -> String {
        func action(_ step: SkillStep) -> String {
            let raw = step.hasStructuredReplayValue ? (step.replayValue ?? "") : (step.plainValue ?? "")
            return formatSimpleStep(key: step.typeKey, value: raw)
        }
        func check(_ check: ScreenCheck) -> String {
            "\"\(check.label)\" is " + (check.visible ? "visible" : "not visible")
        }
        switch SkillParser.parseStep(key: key, rawValue: value) {
        case .condition(let screenCheck, let then):
            return "If \(check(screenCheck)): \(action(then))"
        case .repeatUntil(let screenCheck, let maxIterations, let body):
            return "Repeat until \(check(screenCheck)) (max \(maxIterations)): \(action(body))"
        default:
            return asWritten(key: key, value: value)
        }
    }

    /// Format a press_key step value into natural language.
    /// Input: "return", "l+command", "escape"
    static func formatPressKey(_ value: String) -> String {
        if value.contains("+") {
            let parts = value.split(separator: "+").map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            let keyName = parts[0]
            let modifiers = Array(parts.dropFirst())
            let modStr = modifiers.map { formatModifier($0) }.joined(separator: "+")
            return "Press **\(modStr)+\(keyName.capitalized)**"
        }
        return "Press **\(value.capitalized)**"
    }

    /// Format a modifier name to its display form.
    static func formatModifier(_ mod: String) -> String {
        switch mod.lowercased() {
        case "command": return "Cmd"
        case "shift": return "Shift"
        case "option": return "Option"
        case "control": return "Ctrl"
        default: return mod.capitalized
        }
    }

    /// Format a set_network mode to natural language.
    static func formatNetworkMode(_ mode: String) -> String {
        switch mode {
        case "airplane_on": return "Turn on Airplane Mode"
        case "airplane_off": return "Turn off Airplane Mode"
        case "wifi_on": return "Turn on Wi-Fi"
        case "wifi_off": return "Turn off Wi-Fi"
        case "cellular_on": return "Turn on Cellular"
        case "cellular_off": return "Turn off Cellular"
        default: return "Set network: \(mode)"
        }
    }

    /// Format a measure step value into natural language.
    /// Input might be `{ tap: "Login", until: "Dashboard", max: 5, name: "login_time" }`
    static func formatMeasure(_ value: String) -> String {
        var inner = value
        if inner.hasPrefix("{") && inner.hasSuffix("}") {
            inner = String(inner.dropFirst().dropLast())
        }

        let parts = inner.components(separatedBy: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }

        var action = ""
        var until = ""
        var maxSeconds = ""
        var name = ""

        for part in parts {
            guard let colonIdx = part.firstIndex(of: ":") else { continue }
            let key = String(part[part.startIndex..<colonIdx])
                .trimmingCharacters(in: .whitespaces)
            let val = SkillParser.stripQuotes(
                String(part[part.index(after: colonIdx)...])
                    .trimmingCharacters(in: .whitespaces))

            switch key {
            case "until": until = val
            case "max": maxSeconds = val
            case "name": name = val
            default: action = "\(key) \"\(val)\""
            }
        }

        var result = "Measure"
        if !name.isEmpty { result += " (\(name))" }
        result += ": \(action)"
        if !until.isEmpty { result += " and wait for \"\(until)\"" }
        if !maxSeconds.isEmpty { result += " (max \(maxSeconds)s)" }
        return result
    }
}
