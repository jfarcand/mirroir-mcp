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
// ABOUTME: The windows that choose a relay plan: the plans side by side, and the way to the payment page.
// ABOUTME: Drawing only: the figures are the relay's, and a click calls back.

import SwiftUI

/// The relay is asked what it offers.
struct MenuBarOfferWaitView: View {
    var body: some View {
        MenuBarPage {
            MenuBarTitle(MenuBarText.plansTitle)
            ProgressView().controlSize(.small).accessibilityLabel(MenuBarText.askingRelay)
        } footer: {}
    }
}

/// The plans of the relay, to choose one before this Mac pairs.
struct MenuBarPlansView: View {
    private static let cardWidth: CGFloat = 230
    private static let gap: CGFloat = 16
    private static let margins: CGFloat = 68
    private static let height: CGFloat = 450

    let plans: [RelayPlan]
    let choose: (RelayPlan) -> Void
    let close: () -> Void

    static func size(plans: Int) -> CGSize {
        let cards = CGFloat(plans) * (cardWidth + gap) - gap
        return CGSize(width: max(cards + margins, MenuBarStyle.windowSize.width), height: height)
    }

    var body: some View {
        MenuBarPage(size: Self.size(plans: plans.count)) {
            MenuBarTitle(MenuBarText.plansTitle)
            Text(MenuBarText.relayPitch).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: Self.gap) {
                ForEach(plans, id: \.name) { plan in card(plan) }
            }.fixedSize(horizontal: false, vertical: true)
        } footer: {
            Text(RelayPlanText.footer(plans)).font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
            Spacer()
            Button(MenuBarText.notNow, action: close).buttonStyle(MenuBarButton())
        }
    }

    private func card(_ plan: RelayPlan) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(RelayPlanText.name(plan)).font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if let audience = RelayPlanText.audience(plan) { small(audience) }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(RelayPlanText.price(plan, among: plans)).font(.system(size: 26, weight: .semibold))
                small("a month")
            }
            .padding(.vertical, 10)
            .accessibilityElement(children: .combine)
            if let free = plans.first, let comparison = RelayPlanText.comparison(plan, with: free) {
                Text(comparison).font(.system(size: 14, weight: .semibold))
            }
            small(RelayPlanText.limits(plan)).lineSpacing(2)
            Spacer(minLength: 12)
            Button { choose(plan) } label: {
                Text(RelayPlanText.button(plan)).frame(maxWidth: .infinity)
            }.buttonStyle(MenuBarButton(primary: plan.month == nil))
        }
        .padding(18)
        .frame(width: Self.cardWidth, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(MenuBarStyle.field, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MenuBarStyle.line))
    }

    private func small(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(MenuBarStyle.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// This Mac is paired, and the plan that was chosen is still to be paid.
struct MenuBarPaymentView: View {
    let choice: RelayPlanChoice
    let stay: () -> Void
    let pay: () -> Void

    var body: some View {
        MenuBarPage {
            MenuBarTitle("Finish choosing \(RelayPlanText.name(choice.plan)) in your browser")
            Text("This Mac is paired. The payment page is Stripe’s: mirroir never sees your card.")
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            MenuBarNote("Until you pay, the relay works with the time of \(RelayPlanText.name(choice.free)).")
        } footer: {
            Spacer()
            Button("Stay on \(RelayPlanText.name(choice.free))", action: stay).buttonStyle(MenuBarButton())
            Button("Open the payment page", action: pay).buttonStyle(MenuBarButton(primary: true))
        }
    }
}
