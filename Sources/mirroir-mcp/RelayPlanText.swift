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
// ABOUTME: The words of a relay plan: its price, how its time compares with the free one, and its limits.
// ABOUTME: Every figure comes from what the relay and Stripe say; none is written here.

import Foundation

/// The text of a plan on the app's plan window.
enum RelayPlanText {

    /// Who a plan the app knows is for.
    private static let audiences = ["pro": "For everyday use.", "ultra": "For long days."]
    private static let hoursInWeek = 168
    private static let locale = Locale(identifier: "en_US")

    static func name(_ plan: RelayPlan) -> String { plan.name.prefix(1).uppercased() + plan.name.dropFirst() }

    static func audience(_ plan: RelayPlan) -> String? {
        plan.month == nil ? "To try it." : audiences[plan.name]
    }

    static func button(_ plan: RelayPlan) -> String {
        plan.month == nil ? "Start with \(name(plan))" : "Choose \(name(plan))"
    }

    /// `amount`, in the smallest unit of `currency`, as people write it: "$10", "$9.50".
    static func money(_ amount: Int, currency: String) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .currency
        formatter.currencyCode = currency.uppercased()
        let digits = formatter.maximumFractionDigits
        let value = Decimal(sign: .plus, exponent: -digits, significand: Decimal(amount))
        if amount.isMultiple(of: NSDecimalNumber(decimal: pow(10, digits)).intValue) { formatter.maximumFractionDigits = 0 }
        return formatter.string(from: value as NSDecimalNumber) ?? "\(value) \(currency.uppercased())"
    }

    /// What `plan` costs a month, in the currency of `plans`.
    static func price(_ plan: RelayPlan, among plans: [RelayPlan]) -> String {
        guard let month = plan.month ?? plans.lazy.compactMap(\.month).first else { return "" }
        return money(plan.month?.amount ?? 0, currency: month.currency)
    }

    /// Under the plans: the currency, the taxes, and where to pay.
    static func footer(_ plans: [RelayPlan]) -> String {
        let currency = plans.lazy.compactMap(\.month).first?.currency ?? ""
        let name = currency == "usd" ? "US dollars" : currency.uppercased()
        return "\(name), plus taxes. You pay in your browser, and can change plan later."
    }

    /// How the week of `plan` compares with that of `free`; nil when no whole number says it.
    static func comparison(_ plan: RelayPlan, with free: RelayPlan) -> String? {
        guard !isUnlimited(free.weekMinutes, hours: free.weekHours), free.weekHours == plan.weekHours else { return nil }
        if plan.month == nil { return "The base amount of time" }
        let times = plan.weekMinutes / free.weekMinutes
        guard times > 1, plan.weekMinutes.isMultiple(of: free.weekMinutes) else { return nil }
        return "\(times) times the time of \(name(free))"
    }

    /// The limits of `plan`, in a sentence.
    static func limits(_ plan: RelayPlan) -> String {
        let session = isUnlimited(plan.sessionMinutes, hours: plan.sessionHours)
        let week = isUnlimited(plan.weekMinutes, hours: plan.weekHours)
        let perSession = "\(duration(plan.sessionMinutes)) every \(window(plan.sessionHours))"
        let perWeek = plan.weekHours == hoursInWeek
            ? "\(duration(plan.weekMinutes)) a week"
            : "\(duration(plan.weekMinutes)) every \(window(plan.weekHours))"
        switch (session, week) {
        case (true, true): return "No limit on time."
        case (true, false): return "About \(perWeek), with no \(plan.sessionHours)-hour limit."
        case (false, true): return "About \(perSession), with no other limit."
        case (false, false): return "About \(perSession), \(perWeek)."
        }
    }

    /// As many minutes as the window has, or more, never run out.
    private static func isUnlimited(_ minutes: Int, hours: Int) -> Bool { minutes / 60 >= hours }

    private static func window(_ hours: Int) -> String { hours == 1 ? "hour" : "\(hours) hours" }

    /// "30 minutes", "1 hour", "2.5 hours".
    private static func duration(_ minutes: Int) -> String {
        guard minutes >= 60, minutes.isMultiple(of: 30) else { return minutes == 1 ? "1 minute" : "\(minutes) minutes" }
        let whole = minutes / 60
        if !minutes.isMultiple(of: 60) { return "\(whole).5 hours" }
        return whole == 1 ? "1 hour" : "\(whole) hours"
    }
}
