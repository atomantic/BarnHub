import SwiftUI
import SwiftData

struct ClientDocumentsView: View {
    let clientID: PersistentIdentifier

    var body: some View {
        DocumentListView<Client>(ownerID: clientID)
    }
}

extension ClientDocument: StoredDocument {}

extension Client: DocumentOwner {
    var storedDocuments: [ClientDocument] { documents ?? [] }

    static var missingOwnerTitle: LocalizedStringKey { "Client Not Found" }
    static var missingOwnerSubtitle: LocalizedStringKey { "This client may have been deleted." }

    static var emptyDocumentsSubtitle: LocalizedStringKey {
        "Tap + to upload a contract, agreement, or photo."
    }

    static var documentOwnerLogName: String { "Client" }

    static func documentsDescriptor(for ownerID: PersistentIdentifier) -> FetchDescriptor<ClientDocument> {
        FetchDescriptor<ClientDocument>(
            predicate: #Predicate { $0.client?.persistentModelID == ownerID },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
    }

    func makeDocument(title: String, type: DocumentType, data: Data) -> ClientDocument {
        let document = ClientDocument(title: title, documentType: type, fileData: data)
        document.client = self
        return document
    }
}
