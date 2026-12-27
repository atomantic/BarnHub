import Foundation
import StoreKit

typealias SKTransaction = StoreKit.Transaction

/// Observable purchase state, read by views, so it lives on the main actor.
@MainActor
@Observable
final class StoreService {
    enum PurchaseOutcome: Equatable {
        case purchased
        /// The user backed out, or the request was ignored because StoreKit was busy.
        case cancelled
        /// Waiting on approval (Ask to Buy) or further action; arrives later as a transaction update.
        case pending
        case failed
    }

    private(set) var products: [Product] = []
    private(set) var isPro = false
    private(set) var purchaseInProgress = false
    private(set) var restoreInProgress = false
    private(set) var productsLoadFailed = false
    /// A purchase or restore is running, so another must not start.
    var isBusy: Bool { purchaseInProgress || restoreInProgress }
    /// `AppStore.sync()`, replaceable so tests don't prompt for an Apple Account.
    private let syncStore: @MainActor () async throws -> Void

    // Set once in init and cancelled in (nonisolated) deinit.
    @ObservationIgnored nonisolated(unsafe) private var updateTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var setupTask: Task<Void, Never>?

    nonisolated static let monthlyID = "net.shadowpuppet.BarnBook.pro.monthly"
    nonisolated static let annualID = "net.shadowpuppet.BarnBook.pro.annual"
    nonisolated static let lifetimeID = "net.shadowpuppet.BarnBook.pro.lifetime"
    private nonisolated static let subscriptionIDs: Set<String> = [monthlyID, annualID]
    private static let productIDs: Set<String> = [monthlyID, annualID, lifetimeID]

    var monthlyProduct: Product? { products.first { $0.id == Self.monthlyID } }
    var annualProduct: Product? { products.first { $0.id == Self.annualID } }
    var lifetimeProduct: Product? { products.first { $0.id == Self.lifetimeID } }
    private(set) var hasLifetime = false
    /// An auto-renewing plan is active, which can be true alongside `hasLifetime`.
    private(set) var hasActiveSubscription = false

    /// Pure Lifetime buyers have nothing to manage; anyone still subscribed may need to cancel.
    var needsSubscriptionManagement: Bool {
        Self.needsSubscriptionManagement(hasLifetime: hasLifetime, hasActiveSubscription: hasActiveSubscription)
    }

    nonisolated static func needsSubscriptionManagement(hasLifetime: Bool, hasActiveSubscription: Bool) -> Bool {
        !hasLifetime || hasActiveSubscription
    }

    /// Which kinds of purchase the current entitlements' product IDs amount to.
    nonisolated static func entitlements(for productIDs: [String]) -> (lifetime: Bool, subscription: Bool) {
        (productIDs.contains(lifetimeID), !subscriptionIDs.isDisjoint(with: productIDs))
    }

    #if DEBUG
    private let forceProMode = ProcessInfo.processInfo.arguments.contains("-ForceProMode")
        || UserDefaults.standard.bool(forKey: "ForceProMode")
    #endif

    /// `autoStart: false` skips the initial load and entitlement check, so tests
    /// can set up StoreKit first. Transaction updates are always observed.
    init(
        autoStart: Bool = true,
        syncStore: @escaping @MainActor () async throws -> Void = { try await AppStore.sync() }
    ) {
        self.syncStore = syncStore
        #if DEBUG
        if forceProMode {
            isPro = true
            BarnHubLogger.info("ForceProMode enabled")
        }
        #endif
        // Holds `self` only while handling one update, so the service can be
        // released (and deinit can cancel the listener) between updates.
        updateTask = Task { [weak self] in
            for await result in SKTransaction.updates {
                guard let self else { return }
                await self.handleUpdate(result)
            }
        }
        guard autoStart else { return }
        setupTask = Task { [weak self] in
            await self?.loadProducts()
            await self?.refreshEntitlements()
        }
    }

    deinit {
        updateTask?.cancel()
        setupTask?.cancel()
    }

    func loadProducts() async {
        productsLoadFailed = false
        do {
            let fetched = try await Product.products(for: Self.productIDs)
            products = fetched.sorted { $0.price < $1.price }
            if fetched.isEmpty {
                productsLoadFailed = true
                BarnHubLogger.warning("No products returned from App Store for IDs=\(Self.productIDs)")
            } else {
                BarnHubLogger.success("Loaded \(fetched.count) products")
            }
        } catch {
            productsLoadFailed = true
            BarnHubLogger.error("Failed to load products: \(BarnHubLogger.errorSummary(error))")
        }
    }

    /// Products whose introductory trial this Apple ID can still use. An offer on
    /// the product alone doesn't mean that.
    func trialEligibleProductIDs() async -> Set<String> {
        var eligible: Set<String> = []
        for product in products {
            if let subscription = product.subscription, subscription.introductoryOffer != nil,
               await subscription.isEligibleForIntroOffer {
                eligible.insert(product.id)
            }
        }
        return eligible
    }

    func purchase(_ product: Product) async -> PurchaseOutcome {
        await purchase(productID: product.id) { try await product.purchase() }
    }

    /// The body of `purchase(_:)`. Separate because tests can't create a `Product`.
    func purchase(
        productID: String,
        perform: @MainActor () async throws -> Product.PurchaseResult
    ) async -> PurchaseOutcome {
        guard !isBusy else { return .cancelled }
        purchaseInProgress = true
        defer { purchaseInProgress = false }

        do {
            let result = try await perform()
            switch result {
            case .success(let verification):
                let txn = try checkVerified(verification)
                await txn.finish()
                await refreshEntitlements()
                BarnHubLogger.success("Purchase completed productID=\(productID)")
                return .purchased
            case .userCancelled:
                BarnHubLogger.info("Purchase cancelled by user")
                return .cancelled
            case .pending:
                BarnHubLogger.info("Purchase pending approval")
                return .pending
            @unknown default:
                return .failed
            }
        } catch StoreKitError.userCancelled {
            BarnHubLogger.info("Purchase cancelled by user")
            return .cancelled
        } catch {
            BarnHubLogger.error("Purchase failed: \(BarnHubLogger.errorSummary(error))")
            return .failed
        }
    }

    /// Whether Pro is unlocked after syncing, or nil if ignored because StoreKit was busy.
    func restorePurchases() async -> Bool? {
        guard !isBusy else { return nil }
        restoreInProgress = true
        defer { restoreInProgress = false }

        do {
            try await syncStore()
            await refreshEntitlements()
            BarnHubLogger.success("Restore completed isPro=\(isPro)")
            return isPro
        } catch {
            BarnHubLogger.error("Restore failed: \(BarnHubLogger.errorSummary(error))")
            return false
        }
    }

    func refreshEntitlements() async {
        #if DEBUG
        if forceProMode { return }
        #endif
        var ownedIDs: [String] = []
        for await result in SKTransaction.currentEntitlements {
            guard let txn = try? checkVerified(result) else { continue }
            ownedIDs.append(txn.productID)
        }
        let owned = Self.entitlements(for: ownedIDs)
        hasLifetime = owned.lifetime
        hasActiveSubscription = owned.subscription
        let foundPro = owned.lifetime || owned.subscription
        if isPro != foundPro { isPro = foundPro }
    }

    private func handleUpdate(_ result: VerificationResult<SKTransaction>) async {
        guard let txn = try? checkVerified(result) else { return }
        await txn.finish()
        await refreshEntitlements()
        BarnHubLogger.info("Transaction update productID=\(txn.productID)")
    }

    private nonisolated func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified(_, let error): throw error
        case .verified(let value): return value
        }
    }
}
