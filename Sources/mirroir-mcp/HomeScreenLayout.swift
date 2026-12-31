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
// ABOUTME: Recognizes a page of the Home Screen by its icon grid, in any language and with the search button off.
// ABOUTME: Four columns of short names at the places iOS puts them, on two rows or more.

import HelperLib

enum HomeScreenLayout {

    /// The centers of the icon grid's columns, as fractions of the window's width (72, 166, 263 and 357
    /// of 430 points, measured on an iPhone XR).
    static let columns = [0.167, 0.386, 0.612, 0.83]
    /// How far from its column's center a name may sit, as a fraction of the width.
    static let columnSlack = 0.035
    /// How far apart the names of one row may sit, in points of a full-size window.
    static let rowSlack = 8.0
    /// The least distance between two rows of icons, in points of a full-size window: an icon and its name
    /// fit in it.
    static let rowSpacing = 75.0
    /// Names a row needs, rows a page needs and columns they fill together, to be the grid. A widget can
    /// take half of a row.
    static let namesInRow = 2
    static let rows = 2
    static let columnsFilled = 3
    /// Letters a name needs: the keys of a keypad sit on much the same grid.
    static let lettersInName = 2

    /// Whether `elements` hold the icon grid of a window `windowWidth` points wide.
    static func showsIconGrid(_ elements: [TapPoint], windowWidth: Double) -> Bool {
        let scale = BlockedAppTapGuard.iconScale(windowWidth: windowWidth)
        let names = elements
            .filter { $0.text != CoreMLElementDetector.iconLabel && $0.text.filter(\.isLetter).count >= lettersInName }
            .filter { column(of: $0, windowWidth: windowWidth) != nil }
            .sorted { $0.tapY < $1.tapY }
        var found: [Double] = []
        var filled: Set<Int> = []
        for name in names where found.last.map({ name.tapY - $0 >= rowSpacing * scale }) ?? true {
            let row = names.filter { abs($0.tapY - name.tapY) <= rowSlack * scale }
            let columns = Set(row.compactMap { column(of: $0, windowWidth: windowWidth) })
            guard columns.count >= namesInRow else { continue }
            found.append(name.tapY)
            filled.formUnion(columns)
        }
        return found.count >= rows && filled.count >= columnsFilled
    }

    private static func column(of element: TapPoint, windowWidth: Double) -> Int? {
        columns.firstIndex { abs($0 * windowWidth - element.tapX) <= columnSlack * windowWidth }
    }
}
