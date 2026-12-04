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
// ABOUTME: Runs component detection against live OCR and produces a diagnostic report.
// ABOUTME: Used by the calibrate_component MCP tool to validate component definition .md files.

import Foundation
import HelperLib

/// Runs a single component definition against OCR data and produces a diagnostic report.
/// Pure transformation: all static methods, no stored state.
enum ComponentTester {

    /// Run component detection against OCR elements and produce a diagnostic report.
    ///
    /// Shows each row's properties, what definition matched it (from all definitions),
    /// and whether the target definition specifically would match.
    ///
    /// - Parameters:
    ///   - definition: The component definition being tested.
    ///   - elements: Raw OCR tap points from the screen.
    ///   - screenHeight: Height of the target window for zone calculation.
    ///   - allDefinitions: All loaded component definitions for "what actually matched" comparison.
    /// - Returns: A formatted diagnostic report string.
    static func diagnose(
        definition: ComponentDefinition,
        elements: [TapPoint],
        screenHeight: Double,
        allDefinitions: [ComponentDefinition]
    ) -> String {
        var lines: [String] = []

        // Section 1: Definition summary
        lines.append("=== Component Definition ===")
        lines.append("name: \(definition.name)")
        lines.append(
            "zone: \(definition.matchRules.zone.rawValue) | "
            + "clickable: \(definition.interaction.clickable) | "
            + "click_target: \(definition.interaction.clickTarget.rawValue)"
        )
        lines.append(formatMatchRules(definition.matchRules))

        // Handle empty screen
        guard !elements.isEmpty else {
            lines.append("")
            lines.append("=== Screen Analysis (0 OCR elements) ===")
            lines.append("No OCR elements detected on screen.")
            lines.append("")
            lines.append("=== Results ===")
            lines.append("No matches — screen is empty.")
            return lines.joined(separator: "\n")
        }

        // Classify and group into rows
        let classified = ElementClassifier.classify(
            elements, screenHeight: screenHeight
        )
        let rows = ElementClassifier.groupIntoRows(elements)

        // Build classified index for row lookups
        let classifiedByKey = ComponentDetector.buildClassifiedIndex(classified)

        lines.append("")
        lines.append("=== Screen Analysis (\(elements.count) OCR elements → \(rows.count) rows) ===")

        var matchedRowIndices: [Int] = []

        for (rowIndex, row) in rows.enumerated() {
            let classifiedRow = row.compactMap { point in
                classifiedByKey[ElementClassifier.elementKey(point)]
            }
            guard !classifiedRow.isEmpty else { continue }

            let rowProps = ComponentDetector.computeRowProperties(
                classifiedRow, screenHeight: screenHeight
            )

            // Format row header
            let yRange = rowProps.topY == rowProps.bottomY
                ? "\(Int(rowProps.topY))"
                : "\(Int(rowProps.topY))-\(Int(rowProps.bottomY))"
            lines.append("")
            let avgConfStr = String(format: "%.2f", rowProps.averageConfidence)
            lines.append(
                "Row \(rowIndex) | zone=\(rowProps.zone.rawValue) | "
                + "elements=\(rowProps.elementCount) | "
                + "chevron=\(rowProps.hasChevron) | "
                + "height=\(Int(rowProps.rowHeight))pt | "
                + "y=\(yRange) | "
                + "avg_conf=\(avgConfStr)"
            )

            // Show element texts with roles and confidence
            let elementDescs = classifiedRow.map { el in
                let conf = String(format: "%.2f", el.point.confidence)
                return "\"\(el.point.text)\" (\(el.role.rawValue), \(conf))"
            }
            lines.append("  \(elementDescs.joined(separator: ", "))")

            // What actually matched from all definitions?
            let actualMatch = ComponentScoring.bestMatch(
                definitions: allDefinitions, rowProps: rowProps
            )

            // Would our target definition match in isolation?
            let targetMatch = ComponentScoring.bestMatch(
                definitions: [definition], rowProps: rowProps
            )

            if let targetMatch = targetMatch {
                let marker = actualMatch?.name == targetMatch.name ? "YOUR COMPONENT" : "YOUR COMPONENT (outscored)"
                lines.append("  ✅ Matched: \(targetMatch.name)  ← \(marker)")
                matchedRowIndices.append(rowIndex)
                if let actual = actualMatch, actual.name != targetMatch.name {
                    lines.append("     (actual winner: \(actual.name))")
                }
            } else if let actual = actualMatch {
                lines.append("  → Matched: \(actual.name)")
            } else {
                lines.append("  → No match (unclassified fallback)")
            }

            // If target didn't match, explain why
            if targetMatch == nil {
                let reasons = ComponentScoring.failedConstraints(definition: definition, rowProps: rowProps)
                if !reasons.isEmpty {
                    lines.append("  ⓘ Why '\(definition.name)' didn't match: \(reasons.joined(separator: "; "))")
                }
            }
        }

        // Section 3: Results summary
        lines.append("")
        lines.append("=== Results ===")
        if matchedRowIndices.isEmpty {
            lines.append("❌ \(definition.name) matched 0 rows")
            lines.append("   Check the mismatch reasons above for each row.")
        } else {
            let rowList = matchedRowIndices.map { "Row \($0)" }.joined(separator: ", ")
            lines.append("✅ \(definition.name) matched \(matchedRowIndices.count) row(s): [\(rowList)]")
            for idx in matchedRowIndices {
                let row = rows[idx]
                let elementTexts = row.map { "\"\($0.text)\"" }.joined(separator: ", ")
                let classifiedRow = row.compactMap { classifiedByKey[ElementClassifier.elementKey($0)] }
                let tapTarget = ComponentDetector.selectTapTarget(
                    elements: classifiedRow,
                    rule: definition.interaction.clickTarget,
                    clickable: definition.interaction.clickable)
                let tapDesc = tapTarget.map { "\"\($0.text)\"" } ?? "nil"
                let clickableDesc = definition.interaction.clickable ? "clickable" : "non-clickable"
                lines.append("   Row \(idx): elements=[\(elementTexts)], tapTarget=\(tapDesc) (\(clickableDesc))")
            }
        }

        // Section 4: Detection pipeline view (what BFS actually sees after absorption)
        let detectionView = formatDetectionView(
            classified: classified,
            allDefinitions: allDefinitions,
            screenHeight: screenHeight
        )
        lines.append("")
        lines.append(detectionView)

        return lines.joined(separator: "\n")
    }

    // MARK: - Formatting

    /// Format match rules for the definition summary section.
    static func formatMatchRules(_ rules: ComponentMatchRules) -> String {
        var parts: [String] = []
        parts.append("min_elements=\(rules.minElements)")
        parts.append("max_elements=\(rules.maxElements)")
        parts.append("max_row_height_pt=\(Int(rules.maxRowHeightPt))")

        var optionals: [String] = []
        if let mode = rules.chevronMode {
            optionals.append("chevron_mode=\(mode.rawValue)")
        } else {
            optionals.append("row_has_chevron=\(rules.rowHasChevron.map(String.init) ?? "nil")")
        }
        optionals.append("has_numeric=\(rules.hasNumericValue.map(String.init) ?? "nil")")
        optionals.append("has_long_text=\(rules.hasLongText.map(String.init) ?? "nil")")
        optionals.append("has_dismiss=\(rules.hasDismissButton.map(String.init) ?? "nil")")
        if let minConf = rules.minConfidence {
            optionals.append("min_confidence=\(String(format: "%.2f", minConf))")
        }
        if let excludeNum = rules.excludeNumericOnly {
            optionals.append("exclude_numeric_only=\(excludeNum)")
        }
        if let textPattern = rules.textPattern {
            optionals.append("text_pattern=\(textPattern)")
        }

        return "match_rules: \(parts.joined(separator: ", ")), \(optionals.joined(separator: ", "))"
    }

    // MARK: - Detection Pipeline View

    /// Format the detection pipeline view showing what BFS actually sees after absorption.
    /// Runs full detect() + applyAbsorption() and formats each resulting ScreenComponent.
    static func formatDetectionView(
        classified: [ClassifiedElement],
        allDefinitions: [ComponentDefinition],
        screenHeight: Double
    ) -> String {
        let raw = ComponentDetector.detect(
            classified: classified,
            definitions: allDefinitions,
            screenHeight: screenHeight
        )
        let components = ComponentDetector.applyAbsorption(raw)

        var lines: [String] = []
        lines.append("=== Detection Result (after absorption) ===")

        if components.isEmpty {
            lines.append("No components detected.")
            return lines.joined(separator: "\n")
        }

        let absorbedCount = raw.count - components.count
        lines.append("\(components.count) component(s) (\(absorbedCount) absorbed)")

        for component in components {
            let yRange = component.topY == component.bottomY
                ? "\(Int(component.topY))"
                : "\(Int(component.topY))-\(Int(component.bottomY))"

            // Count how many elements were absorbed from other rows
            let originalCount = raw.first { $0.kind == component.kind && $0.topY == component.topY }
                .map { $0.elements.count } ?? component.elements.count
            let absorbedElements = component.elements.count - originalCount

            var header = "  \(component.kind) [y=\(yRange)] → \(component.elements.count) element(s)"
            if absorbedElements > 0 {
                header += " (\(absorbedElements) absorbed)"
            }
            lines.append(header)

            // Element texts
            let texts = component.elements.map { "\"\($0.point.text)\"" }.joined(separator: ", ")
            lines.append("    \(texts)")

            // Tap target
            if let tap = component.tapTarget {
                let clickDesc = component.definition.interaction.clickResult.rawValue
                lines.append("    tapTarget: \"\(tap.text)\" (\(clickDesc))")
            }
        }

        return lines.joined(separator: "\n")
    }
}
