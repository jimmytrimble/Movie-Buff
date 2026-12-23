import Foundation
import StoreKit
import SwiftUI

/// Product identifiers configured in App Store Connect. Add new products here
/// (e.g. a one-time lifetime unlock) without touching call sites.
enum PremiumProduct: String, CaseIterable {
    case monthly = "com.moviebuff.subscription.monthly"
    case annual = "com.moviebuff.subscription.annual"

    var planName: String {
        switch self {
        case .monthly: return "Monthly"
        case .annual: return "Annual"
        }
    }

    /// The per-period noun used in "X / month" style price lines.
    var periodLabel: String {
        switch self {
        case .monthly: return "month"
        case .annual: return "year"
        }
    }
}

@Observable
@MainActor
final class SubscriptionStore {
    /// Products fetched from StoreKit, matched to `PremiumProduct` entries.
    private(set) var products: [Product] = []
    private(set) var isPurchasing = false
    private(set) var errorMessage: String?
    /// Intro-offer (free trial) eligibility per product id. Absent until loaded;
    /// the paywall only advertises a trial when this says the user qualifies.
    private(set) var introEligibility: [String: Bool] = [:]

    private let service = SubscriptionService()
    private var updatesTask: Task<Void, Never>?

    /// Kick off StoreKit listeners. Call once at app launch.
    func start(onEntitlementChange: @escaping () async -> Void) {
        Task { await loadProducts() }
        updatesTask?.cancel()
        updatesTask = Task { [weak self] in
            // StoreKit posts here for renewals, refunds, and any transaction
            // signed outside our purchase() flow (e.g. Family Sharing, restore).
            for await result in StoreKit.Transaction.updates {
                if case .verified(let transaction) = result {
                    await self?.sync(jws: result.jwsRepresentation, productID: transaction.productID)
                    await onEntitlementChange()
                    await transaction.finish()
                }
            }
        }
    }

    // MARK: - Products

    func loadProducts() async {
        do {
            let ids = PremiumProduct.allCases.map(\.rawValue)
            let fetched = try await Product.products(for: ids)
            self.products = fetched.sorted { $0.price < $1.price }
            // A lapsed subscriber has already used the trial — check eligibility
            // so the paywall never promises a free trial it can't deliver.
            for product in fetched {
                guard let subscription = product.subscription else { continue }
                introEligibility[product.id] = await subscription.isEligibleForIntroOffer
            }
        } catch {
            errorMessage = "We couldn't load the subscription options. Please check your connection and try again."
        }
    }

    func product(for kind: PremiumProduct) -> Product? {
        products.first(where: { $0.id == kind.rawValue })
    }

    /// True only when StoreKit confirmed this user still qualifies for the
    /// product's introductory (free-trial) offer.
    func isEligibleForIntroOffer(_ kind: PremiumProduct) -> Bool {
        introEligibility[kind.rawValue] == true
    }

    // MARK: - Purchase

    /// Runs the StoreKit purchase flow and, on success, forwards the signed
    /// transaction to our backend to flip the user's `isPremium` bit.
    /// Returns `true` if the user is now premium.
    @discardableResult
    func purchase(_ kind: PremiumProduct) async -> Bool {
        guard let product = product(for: kind) else {
            errorMessage = "That subscription isn't available right now."
            return false
        }
        isPurchasing = true
        errorMessage = nil
        defer { isPurchasing = false }

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let transaction):
                    // Send the *signed* JWS (not the decoded jsonRepresentation) so the
                    // server can validate it against Apple.
                    let synced = await sync(jws: verification.jwsRepresentation, productID: transaction.productID)
                    // Always finish the transaction — if the server sync failed,
                    // the updates listener / next launch re-syncs the entitlement.
                    await transaction.finish()
                    if !synced {
                        errorMessage = "Purchase complete — we're activating Premium. Try again in a moment."
                    }
                    return synced
                case .unverified:
                    errorMessage = "We couldn't verify that purchase with the App Store. Please try again."
                    return false
                }
            case .userCancelled:
                return false
            case .pending:
                errorMessage = "Purchase is pending approval. You'll get access once it clears."
                return false
            @unknown default:
                return false
            }
        } catch {
            errorMessage = "Something went wrong with the purchase. Please try again."
            return false
        }
    }

    /// Replays existing purchases through the update stream. Users can trigger
    /// this from the paywall on a fresh install / device change.
    func restore() async {
        do {
            try await AppStore.sync()
        } catch {
            errorMessage = "We couldn't restore purchases. Please try again."
        }
    }

    // MARK: - Sync to backend

    /// Forwards the signed JWS to our server so the User row picks up the new
    /// `subscriptionExpiresAt`. The `jws` must be the `VerificationResult`'s
    /// `jwsRepresentation` (three-segment JWS), not `Transaction.jsonRepresentation`
    /// (the decoded payload) — the server validates and parses the JWS form.
    /// Failures are surfaced but don't crash the flow — on next launch we can retry
    /// with the current entitlement.
    @discardableResult
    private func sync(jws: String, productID: String) async -> Bool {
        do {
            _ = try await service.verifyApple(
                signedTransaction: jws,
                productID: productID
            )
            return true
        } catch {
            errorMessage = "Purchase complete — we're activating Premium. Try again in a moment."
            return false
        }
    }

    /// Called at launch to bring the server in sync if a purchase happened while
    /// the app was offline (or on a different device).
    func syncCurrentEntitlements() async {
        for await result in StoreKit.Transaction.currentEntitlements {
            if case .verified(let transaction) = result {
                await sync(jws: result.jwsRepresentation, productID: transaction.productID)
            }
        }
    }
}
