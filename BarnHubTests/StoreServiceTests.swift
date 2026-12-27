import StoreKit
import SwiftData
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

    func testProPlanKind_offersTrialOnlyWhenEligible() {
        let annual = StoreService.annualID
        XCTAssertEqual(ProPlanKind(productID: annual, trialEligibleIDs: [annual]), .freeTrial)
        XCTAssertEqual(ProPlanKind(productID: annual, trialEligibleIDs: []), .subscription)
        XCTAssertEqual(ProPlanKind(productID: StoreService.lifetimeID, trialEligibleIDs: [annual]), .lifetime)
    }

    /// Going Back and submitting again must edit the added horse, not add a second.
    func testFirstHorse_resubmittingUpdatesTheSameHorse() throws {
        let container = try ModelContainer(
            for: Schema(BarnHubSchema.models),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let toast = ToastState()

        let id = FirstLaunchSheet.saveFirstHorse(nil, name: "Star", breed: "", in: context, toast: toast)
        let again = FirstLaunchSheet.saveFirstHorse(id, name: "Starfire ", breed: "Arabian", in: context, toast: toast)

        XCTAssertEqual(again, id)
        let horses = try context.fetch(FetchDescriptor<Horse>())
        XCTAssertEqual(horses.map(\.name), ["Starfire"])
        XCTAssertEqual(horses.map(\.breed), ["Arabian"])
    }

    // MARK: - Purchase and restore

    /// Holds a fake StoreKit call open until the test releases it.
    @MainActor
    private final class Gate {
        private(set) var calls = 0
        private var continuation: CheckedContinuation<Void, Never>?
        var isWaiting: Bool { continuation != nil }

        func wait() async {
            calls += 1
            await withCheckedContinuation { continuation = $0 }
        }

        func open() {
            continuation?.resume()
            continuation = nil
        }
    }

    func testPurchaseOutcomes() async {
        let service = StoreService()
        let cancelled = await service.purchase(productID: StoreService.annualID) { .userCancelled }
        let pending = await service.purchase(productID: StoreService.annualID) { .pending }
        let dismissed = await service.purchase(productID: StoreService.annualID) { throw StoreKitError.userCancelled }
        let failed = await service.purchase(productID: StoreService.annualID) { throw StoreKitError.notEntitled }
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertEqual(pending, .pending)
        XCTAssertEqual(dismissed, .cancelled)
        XCTAssertEqual(failed, .failed)
        XCTAssertFalse(service.isBusy)
    }

    func testPurchaseIgnoresReentry() async {
        let gate = Gate()
        let service = StoreService(syncStore: { XCTFail("Restore ran during a purchase") })
        let first = Task {
            await service.purchase(productID: StoreService.annualID) {
                await gate.wait()
                return .pending
            }
        }
        while !gate.isWaiting { await Task.yield() }

        let second = await service.purchase(productID: StoreService.annualID) {
            XCTFail("Overlapping purchase")
            return .pending
        }
        let restore = await service.restorePurchases()
        XCTAssertEqual(second, .cancelled)
        XCTAssertNil(restore)
        XCTAssertTrue(service.purchaseInProgress)

        gate.open()
        let outcome = await first.value
        XCTAssertEqual(outcome, .pending)
        XCTAssertFalse(service.purchaseInProgress)
    }

    func testRestoreIgnoresReentry() async {
        let gate = Gate()
        let service = StoreService(syncStore: { await gate.wait() })
        XCTAssertFalse(service.restoreInProgress)
        let first = Task { await service.restorePurchases() }
        while !gate.isWaiting { await Task.yield() }

        let second = await service.restorePurchases()
        XCTAssertNil(second)
        XCTAssertEqual(gate.calls, 1)
        XCTAssertTrue(service.restoreInProgress)

        gate.open()
        _ = await first.value
        XCTAssertFalse(service.restoreInProgress)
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
