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
// ABOUTME: Reads a point or a size out of an Accessibility attribute value, checking its type first.
// ABOUTME: A value of another type, or one that does not hold the asked geometry, reads as nil instead of trapping.

import ApplicationServices
import CoreGraphics

/// Accessibility position and size values. An attribute's value is an untyped
/// `CFTypeRef`; it is read as an `AXValue` only once its type ID says it is one.
enum AXGeometry {

    /// The point `value` holds, or nil.
    static func point(_ value: Any) -> CGPoint? {
        var point = CGPoint.zero
        return read(value, .cgPoint, &point) ? point : nil
    }

    /// The size `value` holds, or nil.
    static func size(_ value: Any) -> CGSize? {
        var size = CGSize.zero
        return read(value, .cgSize, &size) ? size : nil
    }

    private static func read<T>(_ value: Any, _ type: AXValueType, _ out: inout T) -> Bool {
        guard CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() else { return false }
        // Safe cast: the CFTypeID check above confirms the type.
        return AXValueGetValue(unsafeDowncast(value as AnyObject, to: AXValue.self), type, &out)
    }
}
