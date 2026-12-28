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
// ABOUTME: Notices an agent repeating the same sequence of input calls and offers it as one run_steps call.
// ABOUTME: Session accumulator over tools/call; advice in a tool reply reaches the agent when it can use it.

import Foundation
import HelperLib

/// Agents repeat what has worked one call at a time, even with a batching tool
/// on offer: measured on the iPhone, none of them chose run_steps for three
/// searches in a row. So the offer comes at the moment it applies: when the
/// last input calls have the same shape as the ones before them, the reply
/// names the steps to pass. Calls that only read the screen do not break a
/// sequence, because agents check between actions; a failed call or an input
/// tool with no step form starts over. Each shape is offered once.
///
/// The calls are kept per caller: the offer quotes them back, typed text
/// included, so one caller's calls never complete or appear in another's.
final class RepeatedSequenceAdvisor: @unchecked Sendable {

    /// Sequence lengths worth batching: a single call repeated is a retry or a
    /// scroll, and past this length a repeat is more likely chance than habit.
    static let sequenceLengths = 2 ... 6

    private struct Call {
        let tool: String
        let step: String
    }

    /// What one caller has run and been offered.
    private struct History {
        var calls: [Call] = []
        var offered: Set<[String]> = []
    }

    /// Callers remembered at once; the least recently seen one is dropped past it.
    static let maxCallers = 16

    private let lock = NSLock()
    private var histories: [ToolCaller: History] = [:]
    /// Callers, least recently seen first.
    private var order: [ToolCaller] = []

    /// The tool that saves a note: it writes mirroir's own files, not the phone.
    static let noteTool = "save_note"

    /// Record one finished tools/call of `caller`. Returns the advice when
    /// this call completes a sequence's second run by that caller.
    func observe(
        tool: String, arguments: [String: JSONValue], failed: Bool, caller: ToolCaller = .owner
    ) -> String? {
        lock.lock()
        defer { lock.unlock() }
        // A read changes nothing on the phone, and neither does a note about
        // it: neither breaks a sequence of actions in two.
        if PermissionPolicy.readonlyTools.contains(tool) || tool == Self.noteTool { return nil }
        // The viewer is a person at the screen, not an agent to advise:
        // what they type is not kept.
        if caller == .viewer { return nil }
        var history = histories[caller] ?? History()
        defer {
            histories[caller] = history
            order.removeAll { $0 == caller }
            order.append(caller)
            while order.count > Self.maxCallers {
                histories.removeValue(forKey: order.removeFirst())
            }
        }
        guard !failed, let step = Self.step(tool: tool, arguments: arguments) else {
            history.calls.removeAll()
            return nil
        }
        history.calls.append(Call(tool: tool, step: step))
        history.calls = Array(history.calls.suffix(Self.sequenceLengths.upperBound * 2))
        guard let repeated = Self.repeatedRun(in: history.calls),
              history.offered.insert(Self.cycle(of: repeated.map(\.tool))).inserted else {
            return nil
        }
        history.calls.removeAll()
        return Self.advice(for: repeated.map(\.step))
    }

    /// The last calls when they have the same tools, in order, as those right
    /// before them, and more than one tool among them. The shortest such run wins.
    private static func repeatedRun(in calls: [Call]) -> [Call]? {
        for length in sequenceLengths where calls.count >= length * 2 {
            let last = Array(calls.suffix(length))
            let before = calls.dropLast(length).suffix(length)
            guard last.map(\.tool) == before.map(\.tool), Set(last.map(\.tool)).count > 1 else { continue }
            return last
        }
        return nil
    }

    /// One form for every rotation of a sequence: a run that keeps repeating
    /// reads as tap-type-key, then type-key-tap, and it is still one sequence.
    private static func cycle(of tools: [String]) -> [String] {
        tools.indices
            .map { Array(tools[$0...] + tools[..<$0]) }
            .min { $0.joined(separator: " ") < $1.joined(separator: " ") } ?? tools
    }

    private static func advice(for steps: [String]) -> String {
        let list = steps.map { "\"\($0)\"" }.joined(separator: ", ")
        return "You have now run this sequence twice. To run it again in one call, use run_steps "
            + "with steps like [\(list)], changing the values."
    }

    /// The call in run_steps' grammar, or nil for a tool that has no step form.
    private static func step(tool: String, arguments: [String: JSONValue]) -> String? {
        let text = { (key: String) in arguments[key]?.asString() ?? "…" }
        switch tool {
        case "tap":
            if let text = arguments["text"]?.asString() { return "tap: \(text)" }
            // A point read off an image is not a window point, and the step
            // form takes only window points: no step is offered for it.
            guard arguments["image_size"] == nil,
                  let x = arguments["x"]?.asNumber(), let y = arguments["y"]?.asNumber() else { return nil }
            return "tap: \(TapStepPoint.format(x: x, y: y))"
        case "type_text":
            return "type: \(text("text"))"
        case "press_key":
            guard case .array(let modifiers)? = arguments["modifiers"], !modifiers.isEmpty else {
                return "press_key: \(text("key"))"
            }
            let names = modifiers.compactMap { $0.asString() }.map { "\"\($0)\"" }.joined(separator: ", ")
            return "press_key: \(text("key")) modifiers: [\(names)]"
        case "launch_app": return "launch: \(text("name"))"
        case "scroll_to":
            // The step form scrolls down at the centre; a call that named a
            // direction or a place has no step that repeats it.
            let direction = arguments["direction"]?.asString()?.lowercased()
            guard direction == nil || direction == ScrollDirection.down.rawValue,
                  arguments["at"] == nil else { return nil }
            return "scroll_to: \(text("label"))"
        case "open_url": return "open_url: \(text("url"))"
        case "press_home": return "home"
        default: return nil
        }
    }
}
