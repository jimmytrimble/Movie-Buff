import SwiftUI
import StoreKit

struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthStore.self) private var auth
    @Environment(SubscriptionStore.self) private var subscriptions

    /// Reason line shown at the top — lets callers customize (e.g. "Sign in to save movies").
    var reason: String = "Unlock the full Movie Buff experience."

    /// Annual is pre-selected — better value for the user and higher LTV for us.
    @State private var selectedPlan: PremiumProduct = .annual

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 24) {
                        heroBadge
                        Text(reason)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)

                        features

                        planPicker

                        if let error = subscriptions.errorMessage {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }

                        VStack(spacing: 10) {
                            purchaseButton
                            restoreButton
                        }
                        .padding(.horizontal, 24)

                        legalLinks
                        legalFooter
                    }
                    .padding(.vertical, 32)
                }
            }
            .navigationTitle("Premium")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
            .task { await subscriptions.loadProducts() }
        }
        .preferredColorScheme(.dark)
    }

    private var heroBadge: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(
                    colors: [Theme.gold, Theme.goldSoft],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .frame(width: 96, height: 96)
                .shadow(color: Theme.gold.opacity(0.5), radius: 20, y: 6)
            Image(systemName: "star.fill")
                .font(.system(size: 40, weight: .black))
                .foregroundStyle(.black)
        }
        .padding(.top, 8)
    }

    private var features: some View {
        VStack(alignment: .leading, spacing: 14) {
            featureRow(icon: "popcorn.fill", title: "Watch Parties", subtitle: "Swipe with up to 8 friends until you all agree on a movie.")
            featureRow(icon: "play.house.fill", title: "Reels", subtitle: "Discover new trailers, one swipe at a time.")
            featureRow(icon: "person.2.fill", title: "Friends & sharing", subtitle: "Trade recs and message your movie crew.")
            featureRow(icon: "bookmark.fill", title: "Saved list", subtitle: "Keep every movie you want to watch in sync.")
            featureRow(icon: "bubble.left.and.bubble.right.fill", title: "Comments", subtitle: "Join the conversation on every movie.")
        }
        .padding(20)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 24)
    }

    private func featureRow(icon: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Theme.gold)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
    }

    @ViewBuilder
    private var planPicker: some View {
        if subscriptions.products.isEmpty {
            ProgressView().tint(.white.opacity(0.6)).padding(.vertical, 20)
        } else {
            VStack(spacing: 10) {
                ForEach([PremiumProduct.annual, .monthly], id: \.self) { plan in
                    planCard(plan)
                }
            }
            .padding(.horizontal, 24)
        }
    }

    private func planCard(_ plan: PremiumProduct) -> some View {
        let product = subscriptions.product(for: plan)
        let isSelected = selectedPlan == plan
        return Button {
            selectedPlan = plan
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Theme.gold : .white.opacity(0.3))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(plan.planName).font(.headline).foregroundStyle(.white)
                        if plan == .annual, let pct = savingsPercent {
                            Text("SAVE \(pct)%")
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Theme.gold, in: Capsule())
                        }
                    }
                    if let product {
                        Text("\(product.displayPrice) / \(plan.periodLabel)")
                            .font(.subheadline).foregroundStyle(.white.opacity(0.8))
                        if let trial = trialText(plan) {
                            Text(trial).font(.caption.weight(.semibold)).foregroundStyle(Theme.gold)
                        }
                    } else {
                        Text("—").foregroundStyle(.white.opacity(0.4))
                    }
                }
                Spacer()
            }
            .padding(14)
            .background(isSelected ? Theme.accent.opacity(0.15) : Theme.surface,
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(isSelected ? Theme.gold : .white.opacity(0.08), lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// Annual savings vs. paying monthly for a year.
    private var savingsPercent: Int? {
        guard let monthly = subscriptions.product(for: .monthly)?.price,
              let annual = subscriptions.product(for: .annual)?.price else { return nil }
        let yearAtMonthly = monthly * 12
        guard yearAtMonthly > 0 else { return nil }
        let saved = (yearAtMonthly - annual) / yearAtMonthly
        let pct = Int((NSDecimalNumber(decimal: saved).doubleValue * 100).rounded())
        return pct > 0 ? pct : nil
    }

    private func trialText(_ plan: PremiumProduct) -> String? {
        guard let offer = subscriptions.product(for: plan)?.subscription?.introductoryOffer,
              offer.paymentMode == .freeTrial else { return nil }
        let period = offer.period
        let unit: String
        switch period.unit {
        case .day: unit = "day"
        case .week: unit = "week"
        case .month: unit = "month"
        case .year: unit = "year"
        @unknown default: unit = "day"
        }
        let n = period.value
        return "\(n)-\(unit)\(n == 1 ? "" : "s") free trial"
    }

    private var purchaseButton: some View {
        Button {
            Task {
                let ok = await subscriptions.purchase(selectedPlan)
                if ok {
                    Haptics.success()
                    await auth.refreshUser()
                    dismiss()
                }
            }
        } label: {
            HStack {
                if subscriptions.isPurchasing { ProgressView().tint(.black) }
                Text(trialText(selectedPlan) != nil ? "Start Free Trial" : "Start Premium")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                LinearGradient(colors: [Theme.gold, Theme.goldSoft],
                               startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .foregroundStyle(.black)
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(subscriptions.isPurchasing || subscriptions.product(for: selectedPlan) == nil)
    }

    private var restoreButton: some View {
        Button {
            Task {
                await subscriptions.restore()
                await auth.refreshUser()
            }
        } label: {
            Text("Restore Purchase")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.gold)
                .padding(.vertical, 6)
        }
    }

    private var legalLinks: some View {
        HStack(spacing: 14) {
            Link("Terms of Use", destination: Config.termsOfUseURL)
            Text("·").foregroundStyle(.white.opacity(0.3))
            Link("Privacy Policy", destination: Config.privacyPolicyURL)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Theme.gold)
    }

    private var legalFooter: some View {
        Text("Any free trial converts to a paid subscription unless cancelled at least 24 hours before it ends. Payment is charged to your Apple ID at confirmation of purchase. Subscriptions auto-renew unless auto-renew is turned off at least 24 hours before the end of the current period. Manage or cancel in Settings ▸ Apple ID ▸ Subscriptions.")
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.5))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
    }
}
