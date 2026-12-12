import XCTest

/// Delete All Data and Restore All Data's chained dialogs (#76). The second
/// dialog used to be dropped on iPad, so nothing got deleted.
final class DataResetUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-SeedSampleData", "-ForceProMode",
                               "-net.shadowpuppet.BarnBook.hasCompletedFirstLaunch", "YES",
                               "-screenshotRoute", "settings"]
        app.launch()
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openDataManagement() {
        let row = app.buttons["Import / Export"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.navigationBars["Import / Export"].waitForExistence(timeout: 5))
    }

    private func revealButton(_ title: String) -> XCUIElement {
        let button = app.buttons[title].firstMatch
        // SwiftUI only exposes visible List rows on smaller simulator screens.
        for _ in 0..<3 where !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.isHittable)
        return button
    }

    /// The dialog's `title` button, not the same-named row behind the dialog:
    /// the match closest to the dialog's `heading`.
    private func dialogButton(_ title: String, below heading: String) -> XCUIElement {
        let headingY = app.staticTexts[heading].frame.midY
        return app.buttons.matching(identifier: title).allElementsBoundByIndex
            .min { abs($0.frame.midY - headingY) < abs($1.frame.midY - headingY) } ?? app.buttons[title]
    }

    func testDeleteAllData_reachesFinalConfirmationAndDeletes() {
        openDataManagement()
        revealButton("Delete All Data").tap()

        XCTAssertTrue(app.staticTexts["Delete All Data?"].waitForExistence(timeout: 5))
        screenshot("1 Delete All Data")
        app.buttons["Delete Everything"].tap()

        XCTAssertTrue(app.staticTexts["Final Confirmation"].waitForExistence(timeout: 5), "the second dialog appears")
        screenshot("2 Final Confirmation")
        dialogButton("Delete All Data", below: "Final Confirmation").tap()

        XCTAssertTrue(app.staticTexts["All data deleted"].waitForExistence(timeout: 5), "everything was deleted")
        screenshot("3 All data deleted")
    }

    func testDeleteAllData_cancelAtEitherStepKeepsData() {
        openDataManagement()
        revealButton("Delete All Data").tap()
        XCTAssertTrue(app.staticTexts["Delete All Data?"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertFalse(app.staticTexts["Delete All Data?"].waitForExistence(timeout: 2))

        app.buttons["Delete All Data"].firstMatch.tap()
        app.buttons["Keep Documents"].tap()
        XCTAssertTrue(app.staticTexts["Final Confirmation"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertFalse(app.staticTexts["Final Confirmation"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.staticTexts["All data deleted"].waitForExistence(timeout: 2), "nothing was deleted")
    }

    /// Needs a manifest-backed "BarnHub Export" folder in On My iPhone/iPad.
    func testRestore_deleteAllDataThenRestore() throws {
        app.terminate()
        app.launchArguments += ["-BarnHubRestoreTestStore", UUID().uuidString]
        app.launch()
        openDataManagement()
        revealButton("Restore All Data").tap()
        // Files can open on Recents, Browse, or the last folder visited.
        // With only one location, Browse can open local storage directly.
        let browse = app.buttons["Browse"].firstMatch
        let folder = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'BarnHub Export'")).firstMatch
        let local = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'On My'")).firstMatch
        if browse.waitForExistence(timeout: 10), !browse.isSelected { browse.tap() }
        if !folder.waitForExistence(timeout: 3) {
            if !local.exists && browse.exists { browse.tap() }
            if local.waitForExistence(timeout: 3) { local.tap() }
        }
        guard folder.waitForExistence(timeout: 10) else {
            throw XCTSkip("no BarnHub Export folder in On My iPhone/iPad")
        }
        folder.tap()
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()

        XCTAssertTrue(app.buttons["Restore and Keep My Data"].waitForExistence(timeout: 5))
        screenshot("1 Restore choice")
        app.buttons["Delete All Data, Then Restore"].tap()

        XCTAssertTrue(app.staticTexts["Delete All Data, Then Restore?"].waitForExistence(timeout: 5))
        screenshot("2 Documents question")
        app.buttons["Delete Everything"].tap()

        XCTAssertTrue(app.staticTexts["Final Confirmation"].waitForExistence(timeout: 5))
        screenshot("3 Final Confirmation")
        dialogButton("Delete All Data, Then Restore", below: "Final Confirmation").tap()

        XCTAssertTrue(app.staticTexts["Restore Complete"].waitForExistence(timeout: 120))
        screenshot("4 Restore Complete")
    }
}
