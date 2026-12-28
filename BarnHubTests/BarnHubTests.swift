import XCTest
import SwiftData
import UserNotifications
@testable import BarnHub

final class BarnHubTests: XCTestCase {
    var container: ModelContainer!
    var context: ModelContext!

    override func setUp() {
        super.setUp()
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try! ModelContainer(
            for: BarnHubSchema.schema,
            configurations: config
        )
        context = ModelContext(container)
    }

    func testHorseCreation() {
        let horse = Horse()
        horse.name = "Thunder"
        horse.breed = "Thoroughbred"
        context.insert(horse)
        try! context.save()

        let descriptor = FetchDescriptor<Horse>()
        let horses = try! context.fetch(descriptor)
        XCTAssertEqual(horses.count, 1)
        XCTAssertEqual(horses.first?.name, "Thunder")
    }

    func testExistingModel_isNilAfterDelete() {
        let horse = Horse()
        horse.name = "Thunder"
        context.insert(horse)
        try! context.save()
        let id = horse.persistentModelID

        let found: Horse? = context.existingModel(for: id)
        XCTAssertEqual(found?.name, "Thunder")

        // A fresh context hasn't registered the horse, so this takes the fetch path.
        let other = ModelContext(container)
        let fetched: Horse? = other.existingModel(for: id)
        XCTAssertEqual(fetched?.name, "Thunder")

        context.delete(horse)
        let pending: Horse? = context.existingModel(for: id)
        XCTAssertNil(pending, "deleted but not yet saved")

        try! context.save()
        let gone: Horse? = context.existingModel(for: id)
        XCTAssertNil(gone)
        let goneElsewhere: Horse? = ModelContext(container).existingModel(for: id)
        XCTAssertNil(goneElsewhere)
    }

    func testFeedUnitDisplayName_isSingularForOne() {
        XCTAssertEqual(FeedUnit.scoops.displayName(for: 1), "scoop")
        XCTAssertEqual(FeedUnit.scoops.displayName(for: 2), "scoops")
        XCTAssertEqual(FeedUnit.flakes.displayName(for: 0.5), "flakes")
        XCTAssertEqual(FeedUnit.other.displayName(for: 1), "unit")
    }

    func testFeedPlanEntrySummary_usesSingularUnitForOne() {
        let entry = FeedPlanEntry(amount: 1, unit: .scoops)
        XCTAssertTrue(entry.summary.hasPrefix("1 scoop "), entry.summary)
        let two = FeedPlanEntry(amount: 2, unit: .scoops)
        XCTAssertTrue(two.summary.hasPrefix("2 scoops "), two.summary)
    }

    func testFeedPlanEntryUnitSelection_usesProductDefaultAndPreservesHydratedUnit() {
        let product = FeedProduct(name: "Timothy Hay", defaultUnit: .flakes)
        let otherProduct = FeedProduct(name: "Grain", defaultUnit: .cups)
        context.insert(product)
        context.insert(otherProduct)
        let entry = FeedPlanEntry(amount: 2, unit: .lbs)
        entry.product = product

        XCTAssertTrue(FeedPlanEntryUnitSelection.shouldApplyDefault(
            previousID: product.persistentModelID,
            newID: otherProduct.persistentModelID,
            didLoad: true
        ))
        XCTAssertEqual(FeedPlanEntryUnitSelection.unitAfterSelection(
            currentUnit: entry.unit,
            productDefaultUnit: otherProduct.defaultUnit,
            shouldApplyDefault: true
        ), .cups)

        XCTAssertFalse(FeedPlanEntryUnitSelection.shouldApplyDefault(
            previousID: product.persistentModelID,
            newID: product.persistentModelID,
            didLoad: true
        ))
        XCTAssertEqual(FeedPlanEntryUnitSelection.unitAfterSelection(
            currentUnit: entry.unit,
            productDefaultUnit: product.defaultUnit,
            shouldApplyDefault: false
        ), .lbs)

        XCTAssertFalse(FeedPlanEntryUnitSelection.shouldApplyDefault(
            previousID: product.persistentModelID,
            newID: nil,
            didLoad: true
        ))
        XCTAssertEqual(FeedPlanEntryUnitSelection.unitAfterSelection(
            currentUnit: entry.unit,
            productDefaultUnit: nil,
            shouldApplyDefault: false
        ), .lbs)
    }

    func testClientFullName() {
        let client = Client()
        client.firstName = "Jane"
        client.lastName = "Doe"
        XCTAssertEqual(client.fullName, "Jane Doe")
    }

    func testTransactionEnums() {
        let transaction = Transaction()
        transaction.category = .lesson
        XCTAssertEqual(transaction.categoryRaw, "lesson")
        transaction.type = .income
        XCTAssertEqual(transaction.typeRaw, "income")

        // Reverse mapping: rawValue -> enum
        for category in TransactionCategory.allCases {
            XCTAssertEqual(TransactionCategory(rawValue: category.rawValue), category)
        }
        for type in TransactionType.allCases {
            XCTAssertEqual(TransactionType(rawValue: type.rawValue), type)
        }

        // Invalid rawValue returns nil
        XCTAssertNil(TransactionCategory(rawValue: "bogus"))
        XCTAssertNil(TransactionType(rawValue: "bogus"))

        // Verify all category rawValues match expected strings
        XCTAssertEqual(TransactionCategory.boarding.rawValue, "boarding")
        XCTAssertEqual(TransactionCategory.training.rawValue, "training")
        XCTAssertEqual(TransactionCategory.vetBill.rawValue, "vetBill")
        XCTAssertEqual(TransactionCategory.farrier.rawValue, "farrier")
        XCTAssertEqual(TransactionCategory.feed.rawValue, "feed")
        XCTAssertEqual(TransactionCategory.supplies.rawValue, "supplies")
        XCTAssertEqual(TransactionCategory.tack.rawValue, "tack")
        XCTAssertEqual(TransactionCategory.other.rawValue, "other")

        // Verify displayName for vetBill special case
        XCTAssertEqual(TransactionCategory.vetBill.displayName, "Vet Bill")
        XCTAssertEqual(TransactionCategory.lesson.displayName, "Lesson")
        XCTAssertEqual(TransactionType.income.displayName, "Income")
        XCTAssertEqual(TransactionType.expense.displayName, "Expense")
    }

    func testSupplyItemLowStock() {
        let item = SupplyItem()
        item.quantity = 5
        item.reorderThreshold = 10
        XCTAssertTrue(item.isLowStock)
        item.quantity = 15
        XCTAssertFalse(item.isLowStock)
    }

    func testSupplyItem_isLowStock_whenQuantityEqualsThreshold() {
        let item = SupplyItem()
        item.quantity = 10
        item.reorderThreshold = 10
        // quantity <= reorderThreshold should be true at boundary
        XCTAssertTrue(item.isLowStock)
    }

    func testSupplyItem_isLowStock_whenQuantityIsZero() {
        let item = SupplyItem()
        item.quantity = 0
        item.reorderThreshold = 0
        // 0 <= 0 → low stock
        XCTAssertTrue(item.isLowStock)
    }

    func testClientFullName_emptyLastName() {
        let client = Client()
        client.firstName = "Jane"
        client.lastName = ""
        XCTAssertEqual(client.fullName, "Jane")
    }

    func testClientFullName_emptyFirstName() {
        let client = Client()
        client.firstName = ""
        client.lastName = "Doe"
        XCTAssertEqual(client.fullName, "Doe")
    }

    func testClientFullName_bothEmpty() {
        let client = Client()
        client.firstName = ""
        client.lastName = ""
        XCTAssertEqual(client.fullName, "")
    }

    func testReminderNextOccurrence() {
        let calendar = Calendar.current
        let baseDate = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 12))!

        let reminder = Reminder()
        reminder.dueDate = baseDate

        // Once: no next occurrence
        reminder.frequency = .once
        XCTAssertNil(reminder.nextOccurrence())

        // Daily: exactly 1 day later
        reminder.frequency = .daily
        let nextDaily = reminder.nextOccurrence()!
        XCTAssertEqual(calendar.component(.year, from: nextDaily), 2026)
        XCTAssertEqual(calendar.component(.month, from: nextDaily), 3)
        XCTAssertEqual(calendar.component(.day, from: nextDaily), 2)

        // Weekly: exactly 1 week later
        reminder.frequency = .weekly
        let nextWeekly = reminder.nextOccurrence()!
        XCTAssertEqual(calendar.component(.year, from: nextWeekly), 2026)
        XCTAssertEqual(calendar.component(.month, from: nextWeekly), 3)
        XCTAssertEqual(calendar.component(.day, from: nextWeekly), 8)

        // Monthly: exactly 1 month later
        reminder.frequency = .monthly
        let nextMonthly = reminder.nextOccurrence()!
        XCTAssertEqual(calendar.component(.year, from: nextMonthly), 2026)
        XCTAssertEqual(calendar.component(.month, from: nextMonthly), 4)
        XCTAssertEqual(calendar.component(.day, from: nextMonthly), 1)

        // Quarterly: exactly 3 months later
        reminder.frequency = .quarterly
        let nextQuarterly = reminder.nextOccurrence()!
        XCTAssertEqual(calendar.component(.year, from: nextQuarterly), 2026)
        XCTAssertEqual(calendar.component(.month, from: nextQuarterly), 6)
        XCTAssertEqual(calendar.component(.day, from: nextQuarterly), 1)

        // Biannually: exactly 6 months later
        reminder.frequency = .biannually
        let nextBiannual = reminder.nextOccurrence()!
        XCTAssertEqual(calendar.component(.year, from: nextBiannual), 2026)
        XCTAssertEqual(calendar.component(.month, from: nextBiannual), 9)
        XCTAssertEqual(calendar.component(.day, from: nextBiannual), 1)

        // Annually: exactly 1 year later
        reminder.frequency = .annually
        let nextAnnual = reminder.nextOccurrence()!
        XCTAssertEqual(calendar.component(.year, from: nextAnnual), 2027)
        XCTAssertEqual(calendar.component(.month, from: nextAnnual), 3)
        XCTAssertEqual(calendar.component(.day, from: nextAnnual), 1)
    }

    func testHorseClientRelationship() {
        let horse = Horse()
        horse.name = "Star"
        let client = Client()
        client.firstName = "John"
        context.insert(horse)
        context.insert(client)
        horse.clients = [client]
        try! context.save()
        XCTAssertEqual(horse.clients?.count, 1)
    }

    func testCurrencyFormatting() {
        let us = Locale(identifier: "en_US")
        func usd(_ value: Double) -> String { Double.currency(value, code: "USD", locale: us) }
        XCTAssertEqual(usd(150.50), "$150.50")
        XCTAssertEqual(usd(0), "$0.00")
        XCTAssertEqual(usd(-25.99), "-$25.99")
        XCTAssertEqual(usd(1_000_000), "$1,000,000.00")
        XCTAssertEqual(usd(0.01), "$0.01")
        XCTAssertEqual(usd(9999.999), "$10,000.00")
    }

    /// #196: client contacts open tel: and mailto: links.
    func testContactLinks() {
        XCTAssertEqual(URL.phone("(555) 123-4567")?.absoluteString, "tel:5551234567")
        XCTAssertEqual(URL.phone(" +44 20 7946 0958 ")?.absoluteString, "tel:+442079460958")
        XCTAssertEqual(URL.phone("555-123-4567 ext. 89")?.absoluteString, "tel:5551234567")
        XCTAssertNil(URL.phone("ask at the office"))
        XCTAssertNil(URL.phone("1-800-FLOWERS"))
        XCTAssertNil(URL.phone("555-123-4567 / 555-234-5678"))
        XCTAssertEqual(URL.email(" sarah.c@example.com ")?.absoluteString, "mailto:sarah.c@example.com")
        XCTAssertNil(URL.email("no email"))
    }

    /// #39: the test host starts a blank app, not BarnHubApp, so no CloudKit,
    /// StoreKit or notification work runs (and can hang) before the tests.
    @MainActor
    func testUnitTestHostSkipsAppStartup() {
        XCTAssertTrue(BarnHubMain.isUnitTestHost)
        // BarnHubApp.init installs the notification delegate; it never ran.
        XCTAssertNil(UNUserNotificationCenter.current().delegate)
    }

    /// #192: the StoreKit test configuration is a test fixture and stays out of the app.
    func testStoreKitConfigurationShipsOnlyInTheTestBundle() {
        let name = "BarnHubProducts"
        XCTAssertNotNil(Bundle(for: Self.self).url(forResource: name, withExtension: "storekit"))
        XCTAssertNil(Bundle.main.url(forResource: name, withExtension: "storekit"))
    }
}
