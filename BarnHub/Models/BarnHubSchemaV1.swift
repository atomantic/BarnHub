import Foundation
import SwiftData

/// The stored model definitions shipped through 1.7.1. Keep this version frozen.
enum BarnHubSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] {
        [
            Horse.self, Client.self, Transaction.self,
            VetRecord.self, FarrierVisit.self, DentistVisit.self, SupplyItem.self, Reminder.self,
            Invoice.self, WeightEntry.self, ClientDocument.self, HorseDocument.self,
            FeedProduct.self, FeedPlanEntry.self, BarnNote.self, Lesson.self,
        ]
    }

    @Model
    final class Horse {
        var name: String = ""
        var breed: String = ""
        var dateOfBirth: Date = Date.now
        var colorMarkings: String = ""
        var weight: Double = 0
        var medicalNotes: String = ""
        var feedingSchedule: String = ""
        var stallNumber: String = ""
        var genderRaw: String = HorseGender.mare.rawValue
        var purchasePrice: Double = 0
        var isActive: Bool = true
        @Attribute(.externalStorage)
        var photoData: Data? = nil
        var thumbnailData: Data? = nil
        @Relationship(deleteRule: .nullify, inverse: \Client.horses)
        var clients: [Client]?
        @Relationship(deleteRule: .cascade)
        var vetRecords: [VetRecord]? = nil
        @Relationship(deleteRule: .cascade)
        var farrierVisits: [FarrierVisit]? = nil
        @Relationship(deleteRule: .cascade)
        var dentistVisits: [DentistVisit]? = nil
        @Relationship(deleteRule: .cascade)
        var reminders: [Reminder]? = nil
        @Relationship(deleteRule: .cascade)
        var weightEntries: [WeightEntry]? = nil
        @Relationship(deleteRule: .cascade)
        var lessons: [Lesson]? = nil
        @Relationship(deleteRule: .cascade)
        var barnNotes: [BarnNote]? = nil
        @Relationship(deleteRule: .cascade)
        var documents: [HorseDocument]? = nil
        @Relationship(deleteRule: .cascade)
        var feedPlanEntries: [FeedPlanEntry]? = nil

        init() {}
    }

    @Model
    final class Client {
        var firstName: String = ""
        var lastName: String = ""
        var email: String = ""
        var phone: String = ""
        var emergencyContact: String = ""
        var emergencyPhone: String = ""
        var notes: String = ""
        var isActive: Bool = true
        @Relationship(deleteRule: .nullify)
        var horses: [Horse]?
        @Relationship(deleteRule: .cascade)
        var transactions: [Transaction]? = nil
        @Relationship(deleteRule: .cascade)
        var invoices: [Invoice]? = nil
        @Relationship(deleteRule: .cascade)
        var documents: [ClientDocument]? = nil
        @Relationship(deleteRule: .cascade)
        var lessons: [Lesson]? = nil

        init() {}
    }

    @Model
    final class Transaction {
        var amount: Double = 0
        var date: Date = Date.now
        var memo: String = ""
        var categoryRaw: String = TransactionCategory.other.rawValue
        var typeRaw: String = TransactionType.expense.rawValue
        var isPaid: Bool = false
        @Relationship(deleteRule: .nullify)
        var client: Client? = nil

        init() {}
    }

    @Model
    final class VetRecord {
        var date: Date = Date.now
        var vetName: String = ""
        var descriptionText: String = ""
        var cost: Double = 0
        var nextDueDate: Date? = nil
        var notificationKey: UUID? = nil
        var reminderFrequencyRaw: String = ReminderFrequency.once.rawValue
        @Relationship(deleteRule: .nullify)
        var horse: Horse? = nil

        init() {}
    }

    @Model
    final class FarrierVisit {
        var date: Date = Date.now
        var farrierName: String = ""
        var serviceDescription: String = ""
        var cost: Double = 0
        var nextDueDate: Date? = nil
        var notificationKey: UUID? = nil
        @Relationship(deleteRule: .nullify)
        var horse: Horse? = nil

        init() {}
    }

    @Model
    final class DentistVisit {
        var date: Date = Date.now
        var dentistName: String = ""
        var serviceDescription: String = ""
        var cost: Double = 0
        var nextDueDate: Date? = nil
        var notificationKey: UUID? = nil
        @Relationship(deleteRule: .nullify)
        var horse: Horse? = nil

        init() {}
    }

    @Model
    final class SupplyItem {
        var name: String = ""
        var categoryRaw: String = ""
        var quantity: Double = 0
        var unit: String = ""
        var reorderThreshold: Double = 0
        var lastOrderedDate: Date? = nil

        init() {}
    }

    @Model
    final class Reminder {
        var title: String = ""
        var notes: String = ""
        var dueDate: Date = Date.now
        var isCompleted: Bool = false
        var frequencyRaw: String = ReminderFrequency.once.rawValue
        var notificationKey: UUID? = nil
        @Relationship(deleteRule: .nullify)
        var horse: Horse? = nil

        init() {}
    }

    @Model
    final class Invoice {
        var startDate: Date = Date.now
        var endDate: Date = Date.now
        var totalAmount: Double = 0
        var createdAt: Date = Date.now
        @Attribute(.externalStorage)
        var pdfData: Data? = nil
        @Relationship(deleteRule: .nullify)
        var client: Client? = nil

        init() {}
    }

    @Model
    final class WeightEntry {
        var date: Date = Date.now
        var weight: Double = 0
        @Relationship(deleteRule: .nullify)
        var horse: Horse? = nil

        init() {}
    }

    @Model
    final class ClientDocument {
        var title: String = ""
        var createdAt: Date = Date.now
        var typeRaw: String = DocumentType.pdf.rawValue
        @Attribute(.externalStorage)
        var fileData: Data? = nil
        @Relationship(deleteRule: .nullify)
        var client: Client? = nil

        init() {}
    }

    @Model
    final class HorseDocument {
        var title: String = ""
        var createdAt: Date = Date.now
        var typeRaw: String = DocumentType.pdf.rawValue
        @Attribute(.externalStorage)
        var fileData: Data? = nil
        @Relationship(deleteRule: .nullify)
        var horse: Horse? = nil

        init() {}
    }

    @Model
    final class FeedProduct {
        var name: String = ""
        var brand: String = ""
        var notes: String = ""
        var defaultUnitRaw: String = FeedUnit.scoops.rawValue
        @Attribute(.externalStorage)
        var photoData: Data? = nil
        var thumbnailData: Data? = nil
        @Relationship(deleteRule: .nullify)
        var planEntries: [FeedPlanEntry]? = nil

        init() {}
    }

    @Model
    final class FeedPlanEntry {
        var amount: Double = 1.0
        var unitRaw: String = FeedUnit.scoops.rawValue
        var feedTimeRaw: String = FeedTime.morning.rawValue
        var assignedPerson: String = ""
        var notes: String = ""
        @Relationship(deleteRule: .nullify)
        var horse: Horse? = nil
        @Relationship(deleteRule: .nullify)
        var product: FeedProduct? = nil

        init() {}
    }

    @Model
    final class BarnNote {
        var content: String = ""
        var date: Date = Date.now
        var categoryRaw: String = BarnNoteCategory.general.rawValue
        @Relationship(deleteRule: .nullify)
        var horse: Horse? = nil

        init() {}
    }

    @Model
    final class Lesson {
        var date: Date = Date.now
        var duration: Int = 60
        var lessonTypeRaw: String = LessonType.privateLesson.rawValue
        var notes: String = ""
        var cost: Double = 0
        var isPaid: Bool = false
        var frequencyRaw: String = ReminderFrequency.once.rawValue
        var nextDate: Date? = nil
        @Relationship(deleteRule: .nullify)
        var horse: Horse? = nil
        @Relationship(deleteRule: .nullify)
        var client: Client? = nil

        init() {}
    }
}
