import SwiftUI
import SwiftData

struct HorseDocumentsView: View {
    let horseID: PersistentIdentifier

    var body: some View {
        DocumentListView<Horse>(ownerID: horseID)
    }
}

extension HorseDocument: StoredDocument {}

extension Horse: DocumentOwner {
    var storedDocuments: [HorseDocument] { documents ?? [] }

    static var missingOwnerTitle: LocalizedStringKey { "Horse Not Found" }
    static var missingOwnerSubtitle: LocalizedStringKey { "This horse may have been deleted." }

    static var emptyDocumentsSubtitle: LocalizedStringKey {
        "Tap + to upload Coggins tests, health certificates, registration papers, and more."
    }

    static var documentOwnerLogName: String { "Horse" }

    static func documentsDescriptor(for ownerID: PersistentIdentifier) -> FetchDescriptor<HorseDocument> {
        FetchDescriptor<HorseDocument>(
            predicate: #Predicate { $0.horse?.persistentModelID == ownerID },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
    }

    func makeDocument(title: String, type: DocumentType, data: Data) -> HorseDocument {
        let document = HorseDocument(title: title, documentType: type, fileData: data)
        document.horse = self
        return document
    }
}
