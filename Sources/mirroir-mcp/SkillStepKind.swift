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
// ABOUTME: The kinds of skill step, without their values: one case per runnable SkillStep case.
// ABOUTME: Code keyed by a step's type string switches over this enum, so a new kind is a compile error there.

import Foundation

/// The kind of a runnable `SkillStep`, keyed by its YAML type key. `.skipped`
/// and `.invalid` steps carry a free-form type and have no kind.
enum SkillStepKind: String, CaseIterable, Sendable {
    case launch
    case tap
    case type
    case clearField = "clear_field"
    case pressKey = "press_key"
    case swipe
    case waitFor = "wait_for"
    case assertVisible = "assert_visible"
    case assertNotVisible = "assert_not_visible"
    case screenshot
    case home
    case openURL = "open_url"
    case shake
    case scrollTo = "scroll_to"
    case resetApp = "reset_app"
    case setNetwork = "set_network"
    case measure
    case longPress = "long_press"
    case drag
    case switchTarget = "target"
    case scene
    case condition
    case repeatUntil = "repeat"
    case expectChange = "expect_change"

    /// Other type keys the parser accepts for a kind.
    static let aliases: [String: SkillStepKind] = [
        "press_home": .home,
        "switch_target": .switchTarget,
    ]

    /// The kind a step type key names, its aliases included; nil for a key
    /// that names no runnable step (an AI-only or unknown type).
    init?(typeKey: String) {
        guard let kind = SkillStepKind(rawValue: typeKey) ?? Self.aliases[typeKey] else { return nil }
        self = kind
    }
}

extension SkillStep {

    /// The step's kind; nil for a `.skipped` or `.invalid` step.
    var kind: SkillStepKind? {
        switch self {
        case .launch: return .launch
        case .tap: return .tap
        case .type: return .type
        case .clearField: return .clearField
        case .pressKey: return .pressKey
        case .swipe: return .swipe
        case .waitFor: return .waitFor
        case .assertVisible: return .assertVisible
        case .assertNotVisible: return .assertNotVisible
        case .screenshot: return .screenshot
        case .home: return .home
        case .openURL: return .openURL
        case .shake: return .shake
        case .scrollTo: return .scrollTo
        case .resetApp: return .resetApp
        case .setNetwork: return .setNetwork
        case .measure: return .measure
        case .longPress: return .longPress
        case .drag: return .drag
        case .switchTarget: return .switchTarget
        case .scene: return .scene
        case .condition: return .condition
        case .repeatUntil: return .repeatUntil
        case .expectChange: return .expectChange
        case .skipped, .invalid: return nil
        }
    }
}
