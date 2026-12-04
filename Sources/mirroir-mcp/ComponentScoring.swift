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
// ABOUTME: Scores component definitions against row properties for best-match selection.
// ABOUTME: Each constraint a definition sets either holds for the row or is named as failed.

import Foundation

/// Scores component definitions against OCR row properties.
/// Pure transformation: all static methods, no stored state.
enum ComponentScoring {

    /// Score each definition against row properties, return the best match that passes
    /// all non-nil constraints. Returns nil if no definition matches.
    static func bestMatch(
        definitions: [ComponentDefinition],
        rowProps: ComponentDetector.RowProperties
    ) -> ComponentDefinition? {
        var bestDef: ComponentDefinition?
        var bestScore: Double = -1

        for definition in definitions {
            guard let score = scoreMatch(definition: definition, rowProps: rowProps) else {
                continue
            }
            if score > bestScore {
                bestScore = score
                bestDef = definition
            }
        }

        return bestDef
    }

    /// Score how well a definition matches row properties.
    /// Returns nil if any hard constraint fails (`failedConstraints`); otherwise
    /// returns a specificity score.
    static func scoreMatch(
        definition: ComponentDefinition,
        rowProps: ComponentDetector.RowProperties
    ) -> Double? {
        guard failedConstraints(definition: definition, rowProps: rowProps).isEmpty else {
            return nil
        }
        let rules = definition.matchRules
        var score: Double = 0

        // Chevron: a required or matching chevron is worth more than its absence
        if let mode = rules.chevronMode {
            switch mode {
            case .required:
                score += 3.0
            case .forbidden:
                score += 1.0
            case .preferred:
                // Soft constraint: bonus when present, no penalty when absent
                if rowProps.hasChevron {
                    score += 3.0
                }
            }
        } else if let requireChevron = rules.rowHasChevron {
            score += requireChevron ? 3.0 : 1.0
        }

        if rules.hasNumericValue != nil { score += 2.0 }
        if rules.hasLongText != nil { score += 2.0 }
        if rules.hasDismissButton != nil { score += 3.0 }

        // Specificity bonuses: tighter ranges score higher
        let elementRange = rules.maxElements - rules.minElements
        if elementRange < 3 {
            score += 1.0
        }

        // Zone-specific bonus (nav bar and tab bar are more specific)
        if rules.zone == .navBar || rules.zone == .tabBar {
            score += 2.0
        }

        return score
    }

    /// The hard constraints of `definition` that `rowProps` fails, one
    /// human-readable reason each; empty when the row matches. `scoreMatch`
    /// refuses a row with any, and `ComponentTester` shows them as the reasons
    /// a row did not match. A `text_pattern` that is not a valid regular
    /// expression constrains nothing.
    static func failedConstraints(
        definition: ComponentDefinition,
        rowProps: ComponentDetector.RowProperties
    ) -> [String] {
        let rules = definition.matchRules
        var reasons: [String] = []

        if rules.zone != rowProps.zone {
            reasons.append("zone: need \(rules.zone.rawValue), got \(rowProps.zone.rawValue)")
        }
        // When exclude_numeric_only is set, count without bare-digit elements.
        let effectiveCount = rules.excludeNumericOnly == true
            ? rowProps.elementCount - rowProps.numericOnlyCount
            : rowProps.elementCount
        if effectiveCount < rules.minElements {
            reasons.append("too few elements: need ≥\(rules.minElements), got \(effectiveCount)")
        }
        if effectiveCount > rules.maxElements {
            reasons.append("too many elements: need ≤\(rules.maxElements), got \(effectiveCount)")
        }
        if rowProps.rowHeight > rules.maxRowHeightPt {
            reasons.append("row too tall: need ≤\(Int(rules.maxRowHeightPt))pt, got \(Int(rowProps.rowHeight))pt")
        }
        if let mode = rules.chevronMode {
            switch mode {
            case .required:
                if !rowProps.hasChevron { reasons.append("chevron: required but absent") }
            case .forbidden:
                if rowProps.hasChevron { reasons.append("chevron: forbidden but present") }
            case .preferred:
                // Not a mismatch — a missing chevron only scores lower
                break
            }
        } else if let requireChevron = rules.rowHasChevron, requireChevron != rowProps.hasChevron {
            reasons.append("chevron: need \(requireChevron), got \(rowProps.hasChevron)")
        }
        if let requireNumeric = rules.hasNumericValue, requireNumeric != rowProps.hasNumericValue {
            reasons.append("numeric: need \(requireNumeric), got \(rowProps.hasNumericValue)")
        }
        if let requireLongText = rules.hasLongText, requireLongText != rowProps.hasLongText {
            reasons.append("long_text: need \(requireLongText), got \(rowProps.hasLongText)")
        }
        if let requireDismiss = rules.hasDismissButton, requireDismiss != rowProps.hasDismissButton {
            reasons.append("dismiss: need \(requireDismiss), got \(rowProps.hasDismissButton)")
        }
        if let minConf = rules.minConfidence, rowProps.averageConfidence < minConf {
            let got = String(format: "%.2f", rowProps.averageConfidence)
            let need = String(format: "%.2f", minConf)
            reasons.append("confidence: need ≥\(need), got \(got)")
        }
        // At least one element must match the text pattern
        if let pattern = rules.textPattern,
           let regex = try? NSRegularExpression(pattern: pattern) {
            let anyMatch = rowProps.elementTexts.contains { text in
                let range = NSRange(text.startIndex..., in: text)
                return regex.firstMatch(in: text, range: range) != nil
            }
            if !anyMatch {
                reasons.append("text_pattern: no element matches /\(pattern)/")
            }
        }

        return reasons
    }
}
