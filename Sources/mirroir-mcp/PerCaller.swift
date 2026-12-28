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
// ABOUTME: One value per caller of the server, made when that caller first needs it: sessions no other client sees.
// ABOUTME: Bounded: past the cap, the value of the client that has been away longest is dropped, never the owner's.

import Foundation

/// A session accumulator for each caller, so that what one client explores or
/// compiles is not another's to read, extend, end or save.
final class PerCaller<Value: Sendable>: @unchecked Sendable {
    /// Callers remembered at once.
    static var maxCallers: Int { 16 }

    private let make: @Sendable () -> Value
    private let lock = NSLock()
    private var values: [ToolCaller: Value] = [:]
    /// The callers remembered, the one that has been away longest first.
    private var order: [ToolCaller] = []

    /// - Parameter make: a caller's value before it did anything.
    init(_ make: @escaping @Sendable () -> Value) {
        self.make = make
    }

    /// The value of the caller whose tool call is running.
    var current: Value { value(for: ToolCaller.current) }

    func value(for caller: ToolCaller) -> Value {
        lock.withLock {
            order.removeAll { $0 == caller }
            order.append(caller)
            if let known = values[caller] { return known }
            if order.count > Self.maxCallers, let longest = order.firstIndex(where: { $0 != .owner }) {
                values[order.remove(at: longest)] = nil
            }
            let made = make()
            values[caller] = made
            return made
        }
    }
}
