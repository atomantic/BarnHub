import XCTest
@testable import BarnHub

@MainActor
final class StoreServiceTests: XCTestCase {

    // MARK: - Initial state

    func test_storeService_initialState_productsIsEmpty() {
        let service = StoreService()
        // Products are loaded asynchronously from App Store; in test context they won't load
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
        let service = StoreService()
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
}
