import StoreKit
import StoreKitTest
import XCTest
@testable import BarnHub

@MainActor
final class StoreServiceTests: XCTestCase {
    private var session: SKTestSession!

    override func setUp() async throws {
        try await super.setUp()
        // The configuration ships in the test bundle only, not the host app's.
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "BarnHubProducts", withExtension: "storekit"))
        session = try SKTestSession(contentsOf: configuration)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        try await waitUntil("no entitlements left over") { await self.entitledIDs().isEmpty }
    }

    override func tearDown() async throws {
        session?.resetToDefaultState()
        session?.clearTransactions()
        session = nil
        try await super.tearDown()
    }

    // MARK: - Initial state

    func test_storeService_initialState_productsIsEmpty() {
        let service = StoreService(autoStart: false)
        XCTAssertEqual(service.products.count, 0)
    }

    func test_storeService_productIDs_areKnown() {
        XCTAssertEqual(StoreService.monthlyID, "net.shadowpuppet.BarnBook.pro.monthly")
        XCTAssertEqual(StoreService.annualID, "net.shadowpuppet.BarnBook.pro.annual")
    }

    func test_storeService_lifetimeID_isKnown() {
        XCTAssertEqual(StoreService.lifetimeID, "net.shadowpuppet.BarnBook.pro.lifetime")
    }

    func test_storeService_initialState_isNotPro() {
        let service = StoreService(autoStart: false)
        XCTAssertFalse(service.isPro)
        XCTAssertFalse(service.hasLifetime)
        XCTAssertFalse(service.hasActiveSubscription)
    }

    func testEntitlementsTrackSubscriptionIndependentlyOfLifetime() {
        let lifetimeOnly = StoreService.entitlements(for: [StoreService.lifetimeID])
        XCTAssertTrue(lifetimeOnly.lifetime)
        XCTAssertFalse(lifetimeOnly.subscription)

        for id in [StoreService.monthlyID, StoreService.annualID] {
            let both = StoreService.entitlements(for: [StoreService.lifetimeID, id])
            XCTAssertTrue(both.lifetime)
            XCTAssertTrue(both.subscription)
        }
    }

    func testSubscriptionManagementHiddenOnlyForPureLifetime() {
        XCTAssertFalse(StoreService.needsSubscriptionManagement(hasLifetime: true, hasActiveSubscription: false))
        XCTAssertTrue(StoreService.needsSubscriptionManagement(hasLifetime: true, hasActiveSubscription: true))
        XCTAssertTrue(StoreService.needsSubscriptionManagement(hasLifetime: false, hasActiveSubscription: true))
    }

    @MainActor
    func testCurrencyLabelsFollowLocale() {
        XCTAssertEqual(SettingsView.currencyLabel(code: "USD", symbol: "$", locale: Locale(identifier: "en")), "US Dollar ($)")
        XCTAssertEqual(SettingsView.currencyLabel(code: "SEK", symbol: "kr", locale: Locale(identifier: "de")), "Schwedische Krone (kr)")
        XCTAssertEqual(SettingsView.currencyLabel(code: "USD", symbol: "$", locale: Locale(identifier: "fr")).first, "D")
    }

    // MARK: - Loading products

    func testLoadProductsFetchesAllThreeSortedByPrice() async {
        let service = StoreService(autoStart: false)
        await service.loadProducts()

        XCTAssertEqual(service.products.map(\.id), [StoreService.monthlyID, StoreService.annualID, StoreService.lifetimeID])
        XCTAssertEqual(service.monthlyProduct?.id, StoreService.monthlyID)
        XCTAssertEqual(service.annualProduct?.id, StoreService.annualID)
        XCTAssertEqual(service.lifetimeProduct?.id, StoreService.lifetimeID)
        XCTAssertEqual(service.lifetimeProduct?.type, .nonConsumable)
        XCTAssertFalse(service.productsLoadFailed)
    }

    func testLoadProductsFailureIsFlaggedAndClearedOnRetry() async throws {
        let service = StoreService(autoStart: false)
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .loadProducts)
        await service.loadProducts()
        XCTAssertTrue(service.productsLoadFailed)
        XCTAssertTrue(service.products.isEmpty)

        try await session.setSimulatedError(nil, forAPI: .loadProducts)
        await service.loadProducts()
        XCTAssertFalse(service.productsLoadFailed)
        XCTAssertEqual(service.products.count, 3)
    }

    func testAutoStartLoadsProductsAndEntitlements() async throws {
        try await buy(StoreService.lifetimeID, with: StoreService(autoStart: false))
        let service = StoreService()
        try await waitUntil("initial load") { service.products.count == 3 && service.hasLifetime }
        XCTAssertTrue(service.isPro)
    }

    // MARK: - Purchasing

    func testPurchasingSubscriptionsUnlocksProWithoutLifetime() async throws {
        for id in [StoreService.monthlyID, StoreService.annualID] {
            session.clearTransactions()
            try await waitUntil("cleared before \(id)") { await self.entitledIDs().isEmpty }
            let service = StoreService(autoStart: false)
            let product = try await product(id, from: service)

            let purchased = await service.purchase(product)

            XCTAssertTrue(purchased, id)
            XCTAssertTrue(service.isPro, id)
            XCTAssertTrue(service.hasActiveSubscription, id)
            XCTAssertFalse(service.hasLifetime, id)
            XCTAssertFalse(service.purchaseInProgress, id)
        }
    }

    func testPurchasingLifetimeUnlocksProAndLifetime() async throws {
        let service = StoreService(autoStart: false)
        let lifetime = try await product(StoreService.lifetimeID, from: service)

        let purchased = await service.purchase(lifetime)

        XCTAssertTrue(purchased)
        XCTAssertTrue(service.isPro)
        XCTAssertTrue(service.hasLifetime)
        XCTAssertFalse(service.hasActiveSubscription)
        XCTAssertFalse(service.purchaseInProgress)
    }

    func testPendingPurchaseDoesNotUnlock() async throws {
        session.askToBuyEnabled = true
        let service = StoreService(autoStart: false)
        let lifetime = try await product(StoreService.lifetimeID, from: service)

        let purchased = await service.purchase(lifetime)

        XCTAssertFalse(purchased)
        // Pending, not failed: a transaction is waiting for approval.
        XCTAssertTrue(session.allTransactions().contains { $0.state == .deferred })
        assertStillLocked(service)
    }

    func testUnverifiedPurchaseDoesNotUnlock() async throws {
        let service = StoreService(autoStart: false)
        let lifetime = try await product(StoreService.lifetimeID, from: service)
        try await session.setSimulatedError(.verification(.invalidSignature), forAPI: .verification)

        let purchased = await service.purchase(lifetime)

        XCTAssertFalse(purchased)
        assertStillLocked(service)
    }

    func testFailedPurchaseDoesNotUnlock() async throws {
        let service = StoreService(autoStart: false)
        let lifetime = try await product(StoreService.lifetimeID, from: service)
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .purchase)

        let purchased = await service.purchase(lifetime)

        XCTAssertFalse(purchased)
        XCTAssertTrue(session.allTransactions().isEmpty)
        assertStillLocked(service)
    }

    // MARK: - Entitlements

    // Expiry is set up with a lapsed, past-dated purchase rather than
    // `expireSubscription` on a live one: after that call StoreKit often keeps
    // listing the plan in `currentEntitlements` for more than ten seconds.

    func testExpiredSubscriptionDoesNotUnlock() async throws {
        try await buyLapsedMonthlyPlan()

        let service = StoreService(autoStart: false)
        await service.refreshEntitlements()

        XCTAssertFalse(service.isPro)
        XCTAssertFalse(service.hasActiveSubscription)
    }

    func testRefundedSubscriptionRevokesPro() async throws {
        let service = StoreService(autoStart: false)
        try await buy(StoreService.monthlyID, with: service)
        XCTAssertTrue(service.isPro)

        try refund(StoreService.monthlyID)

        try await refresh(service, until: "refunded") { !service.isPro }
        XCTAssertFalse(service.hasActiveSubscription)
    }

    func testRefundedLifetimeRevokesPro() async throws {
        let service = StoreService(autoStart: false)
        try await buy(StoreService.lifetimeID, with: service)
        XCTAssertTrue(service.hasLifetime)

        try refund(StoreService.lifetimeID)

        try await refresh(service, until: "refunded") { !service.isPro }
        XCTAssertFalse(service.hasLifetime)
    }

    func testLifetimeKeepsProWhenSubscriptionIsRefunded() async throws {
        let service = StoreService(autoStart: false)
        try await buy(StoreService.monthlyID, with: service)
        try await buy(StoreService.lifetimeID, with: service)
        XCTAssertTrue(service.hasLifetime)
        XCTAssertTrue(service.hasActiveSubscription)
        XCTAssertTrue(service.needsSubscriptionManagement)

        try refund(StoreService.monthlyID)

        try await refresh(service, until: "subscription refunded") { !service.hasActiveSubscription }
        XCTAssertTrue(service.isPro)
        XCTAssertTrue(service.hasLifetime)
        XCTAssertFalse(service.needsSubscriptionManagement)
    }

    func testLifetimeTakesOverFromExpiredSubscription() async throws {
        try await buyLapsedMonthlyPlan()
        let service = StoreService(autoStart: false)

        try await buy(StoreService.lifetimeID, with: service)

        XCTAssertTrue(service.hasLifetime)

        XCTAssertTrue(service.isPro)
        XCTAssertFalse(service.hasActiveSubscription)
        XCTAssertFalse(service.needsSubscriptionManagement)
    }

    // MARK: - Restoring

    func testRestoreReturnsTrueWhenEntitled() async throws {
        try await buy(StoreService.lifetimeID, with: StoreService(autoStart: false))
        let service = StoreService(autoStart: false)

        let restored = await service.restorePurchases()

        XCTAssertTrue(restored)
        XCTAssertTrue(service.hasLifetime)
    }

    func testRestoreReturnsFalseWithNothingToRestore() async {
        let service = StoreService(autoStart: false)
        let restored = await service.restorePurchases()
        XCTAssertFalse(restored)
        XCTAssertFalse(service.isPro)
    }

    func testRestoreReturnsFalseWhenSyncFails() async throws {
        // Entitled, so only the sync error can make restore report failure.
        try await buy(StoreService.lifetimeID, with: StoreService(autoStart: false))
        let service = StoreService(autoStart: false)
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .appStoreSync)

        let restored = await service.restorePurchases()

        XCTAssertFalse(restored)
    }

    // MARK: - Transaction updates and release

    // A refund made outside the service stands in for external changes. An
    // external `buyProduct` is delivered too, but now and then StoreKit still
    // reports no entitlement while it is handled, so it can't be asserted.

    func testExternalRefundArrivesThroughTransactionUpdates() async throws {
        let service = StoreService(autoStart: false)
        try await buy(StoreService.lifetimeID, with: service)

        try refund(StoreService.lifetimeID)

        // Nothing here asks for a refresh: only the update listener can.
        try await waitUntil("update handled") { !service.isPro && !service.hasLifetime }
    }

    func testListeningServiceIsReleased() async throws {
        var service: StoreService? = StoreService(autoStart: false)
        weak var released = service
        // Handling an update proves the listener is running before the release.
        try await buy(StoreService.lifetimeID, with: XCTUnwrap(service))
        try refund(StoreService.lifetimeID)
        try await waitUntil("update handled") { service?.isPro == false }

        service = nil

        try await waitUntil("service released") { released == nil }
    }

    // MARK: - Helpers

    private func product(_ id: String, from service: StoreService) async throws -> Product {
        await service.loadProducts()
        return try XCTUnwrap(service.products.first { $0.id == id })
    }

    private func entitledIDs() async -> [String] {
        var ids: [String] = []
        for await result in SKTransaction.currentEntitlements {
            ids.append(result.unsafePayloadValue.productID)
        }
        return ids
    }

    /// A monthly plan bought 90 days ago and cancelled, so it has already expired.
    private func buyLapsedMonthlyPlan() async throws {
        try await session.buyProduct(
            identifier: StoreService.monthlyID,
            options: [.purchaseDate(Date(timeIntervalSinceNow: -90 * 86_400), renewalBehavior: .cancelImmediately)]
        )
        // The purchase exists, so an empty entitlement list means it expired.
        XCTAssertTrue(session.allTransactions().contains { $0.productIdentifier == StoreService.monthlyID })
    }

    private func refund(_ productID: String) throws {
        let transaction = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == productID })
        try session.refundTransaction(identifier: transaction.identifier)
    }

    /// What an incomplete purchase leaves behind. Deliberately no second read
    /// of `currentEntitlements`: it can still list an earlier test's purchase.
    private func assertStillLocked(_ service: StoreService) {
        XCTAssertFalse(service.isPro)
        XCTAssertFalse(service.hasLifetime)
        XCTAssertFalse(service.purchaseInProgress)
    }

    /// Buys through the service, which refreshes its entitlements before
    /// returning. Entitlements from `session.buyProduct` can show up late.
    private func buy(_ id: String, with service: StoreService) async throws {
        let product = try await product(id, from: service)
        let purchased = await service.purchase(product)
        XCTAssertTrue(purchased, id)
    }

    private func refresh(_ service: StoreService, until what: String, _ condition: () -> Bool) async throws {
        try await waitUntil(what) {
            await service.refreshEntitlements()
            return condition()
        }
    }

    /// StoreKit test changes reach the app asynchronously, so poll for them.
    /// The limit is generous for loaded machines; a passing wait ends at once.
    private func waitUntil(
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while await !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for: \(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
