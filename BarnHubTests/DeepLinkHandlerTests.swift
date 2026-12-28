import SwiftData
import SwiftUI
import XCTest
@testable import BarnHub

final class DeepLinkHandlerTests: XCTestCase {

    func testHorsesDeepLink() {
        let router = Router()
        let url = URL(string: "barnhub://horses")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .horses)
        XCTAssertTrue(router.horsesPath.isEmpty)
    }

    func testClientsDeepLink() {
        let router = Router()
        let url = URL(string: "barnhub://clients")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .clients)
        XCTAssertTrue(router.clientsPath.isEmpty)
    }

    func testAccountingDeepLink() {
        let router = Router()
        let url = URL(string: "barnhub://accounting")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .accounting)
        XCTAssertTrue(router.accountingPath.isEmpty)
    }

    func testScheduleDeepLink() {
        let router = Router()
        let url = URL(string: "barnhub://schedule")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .schedule)
    }

    func testBarnDeepLinkMapsToScheduleTab() {
        let router = Router()
        let url = URL(string: "barnhub://barn")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .schedule)
    }

    func testSuppliesDeepLink() {
        let router = Router()
        let url = URL(string: "barnhub://supplies")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertEqual(router.homePath, NavigationPath([BarnRoute.supplies]))
    }

    func testReportsDeepLink() {
        let router = Router()
        let url = URL(string: "barnhub://reports")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertEqual(router.homePath.count, 1)
    }

    func testBarnSuppliesPathComponent() {
        let router = Router()
        let url = URL(string: "barnhub://barn/supplies")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .schedule)
        XCTAssertEqual(router.schedulePath, NavigationPath([BarnRoute.supplies]))
    }

    func testBarnRemindersPathComponent() {
        let router = Router()
        let url = URL(string: "barnhub://barn/reminders")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .schedule)
        XCTAssertEqual(router.schedulePath.count, 1)
    }

    func testScheduleSuppliesPathComponent() {
        let router = Router()
        let url = URL(string: "barnhub://schedule/supplies")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .schedule)
        XCTAssertEqual(router.schedulePath, NavigationPath([BarnRoute.supplies]))
    }

    func testHomeDeepLinkPopsHomeAndSelectsIt() {
        let router = Router()
        router.switchTab(.horses)
        router.navigate(to: HomeRoute.reports, tab: .home)
        DeepLinkHandler.handle(url: URL(string: "barnhub://home")!, router: router)

        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertTrue(router.homePath.isEmpty)
    }

    func testScheduleRecordTypePathComponents() {
        for type in ["vet", "farrier", "dentist"] {
            let router = Router()
            DeepLinkHandler.handle(url: URL(string: "barnhub://schedule/\(type)")!, router: router)

            XCTAssertEqual(router.selectedTab, .schedule, type)
            XCTAssertEqual(router.schedulePath.count, 1, type)
        }
    }

    func testInvalidHostDoesNotChangeTab() {
        let router = Router()
        let originalTab = router.selectedTab
        let url = URL(string: "barnhub://nonexistent")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, originalTab)
        XCTAssertTrue(router.homePath.isEmpty)
        XCTAssertTrue(router.horsesPath.isEmpty)
        XCTAssertTrue(router.clientsPath.isEmpty)
        XCTAssertTrue(router.schedulePath.isEmpty)
        XCTAssertTrue(router.accountingPath.isEmpty)
    }

    func testWrongSchemeIsIgnored() {
        let router = Router()
        let url = URL(string: "https://horses")!
        DeepLinkHandler.handle(url: url, router: router)

        // Should remain on default tab with no navigation
        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertTrue(router.horsesPath.isEmpty)
    }

    func testSubscriptionPaywallDeepLink() {
        let router = Router()
        let url = URL(string: "barnhub://subscription/paywall")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertEqual(router.homePath.count, 1)
    }

    func testSubscriptionWithoutPathGoesToPaywall() {
        let router = Router()
        let url = URL(string: "barnhub://subscription")!
        DeepLinkHandler.handle(url: url, router: router)

        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertEqual(router.homePath.count, 1)
    }

    func testDeepLinkResetsExistingPathBeforeNavigating() {
        let router = Router()
        // Pre-populate horses path
        let route: any AppRoute = HorseRoute.detail(Horse().persistentModelID)
        router.navigate(to: route, tab: .horses)
        router.navigate(to: route, tab: .horses)
        XCTAssertEqual(router.horsesPath.count, 2)

        // Deep link to horses should reset the path
        let url = URL(string: "barnhub://horses")!
        DeepLinkHandler.handle(url: url, router: router)
        XCTAssertTrue(router.horsesPath.isEmpty)
    }

    func testValidDeepLinksDismissAnOpenFormSheet() {
        let links = [
            "home", "horses", "clients", "accounting", "barn", "schedule/vet",
            "supplies", "reports", "subscription", "subscription/paywall",
        ]
        for link in links {
            let router = routerWithOpenForm()
            DeepLinkHandler.handle(url: URL(string: "barnhub://\(link)")!, router: router)

            XCTAssertNil(router.presentedForm, link)
            XCTAssertTrue(router.formPath.isEmpty, link)
        }
    }

    func testUnrecognizedURLsLeaveAnOpenFormSheetAlone() {
        for link in ["barnhub://nonexistent", "barnhub://subscription/other", "https://horses"] {
            let router = routerWithOpenForm()
            let formID = router.presentedForm?.id
            DeepLinkHandler.handle(url: URL(string: link)!, router: router)

            XCTAssertNotNil(formID, link)
            XCTAssertEqual(router.presentedForm?.id, formID, link)
            XCTAssertEqual(router.formPath.count, 1, link)
        }
    }

    /// An iPad or Mac router with a form sheet open and a screen pushed inside it.
    private func routerWithOpenForm() -> Router {
        let router = Router()
        router.presentsFormsAsSheets = true
        router.navigate(to: ClientRoute.edit(nil), tab: .clients)
        router.navigate(to: SubscriptionRoute.paywall)
        return router
    }

    /// The system only routes barnhub:// URLs (notification taps, simctl openurl,
    /// links from other apps) to the app when the host app's Info.plist registers
    /// the scheme (#78).
    func testHostAppRegistersBarnhubURLScheme() throws {
        let urlTypes = try XCTUnwrap(
            Bundle.main.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]],
            "Info.plist has no CFBundleURLTypes"
        )
        let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        XCTAssertTrue(schemes.contains("barnhub"), "Registered schemes: \(schemes)")
    }
}
