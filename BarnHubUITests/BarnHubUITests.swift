import XCTest

final class BarnHubUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        // Sample data lives in an in-memory store, so nothing typed here persists.
        app.launchArguments = [
            "-SeedSampleData", "-ForceProMode",
            "-net.shadowpuppet.BarnBook.hasCompletedFirstLaunch", "YES",
            "-net.shadowpuppet.BarnBook.appLocale", "en",
            "-net.shadowpuppet.BarnBook.currencyCode", "USD",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
        ]
        app.launch()
    }

    /// #35: an amount typed on the decimal pad without a currency symbol, and
    /// without pressing Return (the pad has none), is saved.
    func testTypedAmountWithoutSymbolIsSaved() {
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 5))
        tabBar.buttons["Accounting"].tap()
        let newTransaction = app.buttons["New Transaction"].firstMatch
        XCTAssertTrue(newTransaction.waitForExistence(timeout: 5))
        newTransaction.tap()

        let memo = "UI test \(Int(Date().timeIntervalSince1970))"
        let memoField = app.textFields["Memo"]
        XCTAssertTrue(memoField.waitForExistence(timeout: 5))
        memoField.tap()
        memoField.typeText(memo)

        // Type the amount last and save straight away, so nothing but the
        // keystrokes themselves can commit it.
        let amount = app.textFields["Amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        amount.tap()
        amount.typeText("12.50")

        app.buttons["Save"].tap()

        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", memo)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "saved transaction listed")
        XCTAssertTrue(row.label.contains("12.50"), "saved amount: \(row.label)")
    }
}
