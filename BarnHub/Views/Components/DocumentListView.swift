import SwiftUI
import SwiftData
import PhotosUI
import UniformTypeIdentifiers

protocol StoredDocument: PersistentModel {
    var title: String { get }
    var createdAt: Date { get }
    var typeRaw: String { get }
    var fileData: Data? { get }
    var documentType: DocumentType { get }
    var fileExtension: String { get }
}

protocol DocumentOwner: PersistentModel {
    associatedtype Document: StoredDocument

    var storedDocuments: [Document] { get }
    static var missingOwnerTitle: LocalizedStringKey { get }
    static var missingOwnerSubtitle: LocalizedStringKey { get }
    static var emptyDocumentsSubtitle: LocalizedStringKey { get }
    static var documentOwnerLogName: String { get }
    static func documentsDescriptor(for ownerID: PersistentIdentifier) -> FetchDescriptor<Document>
    func makeDocument(title: String, type: DocumentType, data: Data) -> Document
}

struct DocumentListView<Owner: DocumentOwner>: View {
    let ownerID: PersistentIdentifier
    @Environment(\.modelContext) private var modelContext

    @State private var showPDFPicker = false
    @State private var showPhotoPicker = false
    @State private var showCamera = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var photoLoadTask: Task<Void, Never>?
    @State private var fileImportTask: Task<Void, Never>?
    /// A count, not a flag: a photo and a PDF import can overlap, and a replaced
    /// task finishes after its successor starts.
    @State private var importsInFlight = 0
    @State private var showDeleteConfirmation = false
    @State private var documentToDelete: PendingDeletion?
    @State private var toast = ToastState()
    @State private var previewURL: URL?
    @State private var shareFile: SharedFile?

    private var owner: Owner? {
        modelContext.existingModel(for: ownerID)
    }

    var body: some View {
        let currentOwner = owner

        Group {
            if currentOwner == nil {
                EmptyStateView(
                    icon: "exclamationmark.triangle",
                    title: Owner.missingOwnerTitle,
                    subtitle: Owner.missingOwnerSubtitle
                )
            } else {
                QueryContent(Owner.documentsDescriptor(for: ownerID)) { documents in
                    if documents.isEmpty {
                        EmptyStateView(
                            icon: "doc.text",
                            title: "No Documents",
                            subtitle: Owner.emptyDocumentsSubtitle
                        )
                    } else {
                        List {
                            ForEach(documents, id: \.persistentModelID) { doc in
                                documentRow(doc)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button("Delete", role: .destructive) {
                                            documentToDelete = PendingDeletion(id: doc.persistentModelID, name: doc.title)
                                            showDeleteConfirmation = true
                                        }
                                        Button("Share") {
                                            shareDocument(doc)
                                        }
                                        .tint(.blue)
                                    }
                                    .contextMenu {
                                        Button {
                                            previewDocument(doc)
                                        } label: {
                                            Label("Preview", systemImage: "eye")
                                        }
                                        Button {
                                            shareDocument(doc)
                                        } label: {
                                            Label("Share", systemImage: "square.and.arrow.up")
                                        }
                                        Button(role: .destructive) {
                                            documentToDelete = PendingDeletion(id: doc.persistentModelID, name: doc.title)
                                            showDeleteConfirmation = true
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Documents")
        .inlineNavTitle()
        .toolbar {
            if importsInFlight > 0 {
                ToolbarItem(placement: .primaryAction) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Importing…")
                }
            }
            if currentOwner != nil {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            showPDFPicker = true
                        } label: {
                            Label("Import PDF", systemImage: "doc.fill")
                        }
                        Button {
                            showPhotoPicker = true
                        } label: {
                            Label("Choose Photo", systemImage: "photo.fill")
                        }
                        #if os(iOS)
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            Button {
                                showCamera = true
                            } label: {
                                Label("Take Photo", systemImage: "camera.fill")
                            }
                        }
                        #endif
                    } label: {
                        Label("Add Document", systemImage: "plus")
                    }
                    .modalBackground(isBlocked: showDeleteConfirmation)
                }
            }
        }
        .fileImporter(
            isPresented: $showPDFPicker,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: false
        ) { result in
            handlePDFImport(result)
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhoto, matching: .images)
        .onChange(of: selectedPhoto) { _, newItem in
            guard let newItem else { return }
            photoLoadTask?.cancel()
            importsInFlight += 1
            photoLoadTask = Task {
                defer { importsInFlight -= 1 }
                do {
                    if let data = try await newItem.loadTransferable(type: Data.self) {
                        let jpeg = await ImageProcessing.downsampledJPEGInBackground(
                            from: data, maxPixelSize: ImageProcessing.documentMaxPixelSize
                        )
                        guard !Task.isCancelled else { return }
                        if let jpeg {
                            addDocument(title: appLocalized("Photo \(Date.now.shortFormatted)", comment: "Default title for an imported photo document; argument is the formatted date"), type: .photo, data: jpeg)
                        } else {
                            showPhotoLoadError()
                        }
                    } else if !Task.isCancelled {
                        showPhotoLoadError()
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    showPhotoLoadError()
                }
                if !Task.isCancelled { selectedPhoto = nil }
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showCamera) {
            CameraView { capture in
                photoLoadTask?.cancel()
                importsInFlight += 1
                photoLoadTask = Task {
                    defer { importsInFlight -= 1 }
                    let jpeg = await ImageProcessing.downsampledJPEGInBackground(
                        from: capture.image,
                        orientation: capture.orientation,
                        maxPixelSize: ImageProcessing.documentMaxPixelSize
                    )
                    guard !Task.isCancelled else { return }
                    if let jpeg {
                        addDocument(title: appLocalized("Scan \(Date.now.shortFormatted)", comment: "Default title for a camera-scanned photo document; argument is the formatted date"), type: .photo, data: jpeg)
                    } else {
                        showPhotoLoadError()
                    }
                }
            }
        }
        #endif
        .modalOverlay(isPresented: showDeleteConfirmation) {
            ConfirmationDialog(
                isPresented: $showDeleteConfirmation,
                title: "Delete Document",
                message: "Are you sure you want to delete \"\(documentToDelete?.name ?? "this document")\"?",
                confirmTitle: "Delete",
                confirmRole: .destructive
            ) {
                guard let pending = documentToDelete,
                      let doc: Owner.Document = modelContext.existingModel(for: pending.id) else {
                    documentToDelete = nil
                    return
                }
                if modelContext.deleteWithLogging(doc) {
                    toast.show(appLocalized("Document deleted", comment: "Toast after deleting a document"))
                } else {
                    toast.show(appLocalized("Failed to delete data"), isError: true)
                }
                documentToDelete = nil
            }
        }
        .toast(toast)
        .onDisappear {
            photoLoadTask?.cancel()
            fileImportTask?.cancel()
        }
        .documentPresentation(preview: $previewURL, share: $shareFile)
    }

    private func documentRow(_ doc: Owner.Document) -> some View {
        Button {
            previewDocument(doc)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: doc.documentType.icon)
                    .foregroundStyle(.barnGreen)
                    .font(.title3)
                    .frame(width: 32)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(doc.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(doc.createdAt.shortFormatted)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(doc.documentType.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)  // not .tint(.primary): a hierarchical tint can loop endlessly on Mac Catalyst
    }

    private func handlePDFImport(_ result: Result<[URL], Error>) {
        let url: URL
        switch result {
        case .success(let urls):
            guard let first = urls.first else { return }
            url = first
        case .failure(let error):
            BarnHubLogger.error("PDF picker failed \(BarnHubLogger.errorSummary(error))")
            toast.show(appLocalized("Could not open file: \(error.localizedDescription)", comment: "File open error"), isError: true)
            return
        }
        fileImportTask?.cancel()
        importsInFlight += 1
        fileImportTask = Task {
            defer { importsInFlight -= 1 }
            do {
                let data = try await DocumentImport.readFile(at: url)
                guard !Task.isCancelled else { return }
                addDocument(title: url.deletingPathExtension().lastPathComponent, type: .pdf, data: data)
            } catch {
                guard !Task.isCancelled else { return }
                BarnHubLogger.error("PDF import failed \(BarnHubLogger.errorSummary(error))")
                toast.show(error.localizedDescription, isError: true)
            }
        }
    }

    private func showPhotoLoadError() {
        toast.show(appLocalized("Failed to load photo", comment: "Photo loading error"), isError: true)
    }

    private func addDocument(title: String, type: DocumentType, data: Data) {
        guard !modelContext.isDeletedRecord(ownerID, as: Owner.self), let owner else {
            toast.show(appLocalized("This item was deleted", comment: "Toast when saving a record that was deleted elsewhere"), isError: true)
            return
        }
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        modelContext.insert(owner.makeDocument(title: title, type: type, data: data))
        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.show(appLocalized("Document added", comment: "Toast after importing a document"))
        BarnHubLogger.success("\(Owner.documentOwnerLogName) document added type=\(type.rawValue) documents=\(owner.storedDocuments.count)")
    }

    /// Opens the document in Quick Look, so a photo or PDF can be read in place.
    private func previewDocument(_ doc: Owner.Document) {
        guard let url = writeTempFile(for: doc) else { return }
        previewURL = url
    }

    private func shareDocument(_ doc: Owner.Document) {
        guard let url = writeTempFile(for: doc) else { return }
        shareFile = SharedFile(url: url)
    }

    private func writeTempFile(for doc: Owner.Document) -> URL? {
        guard let data = doc.fileData else {
            // A document synced from another device can arrive before its file does.
            BarnHubLogger.warning("Document has no file data yet type=\(doc.typeRaw)")
            toast.show(appLocalized("This file is still downloading from iCloud. Try again in a moment.", comment: "Toast when a synced document's file hasn't arrived yet"), isError: true)
            return nil
        }
        do {
            return try ShareTempFiles.write(data, fileName: doc.title, fileExtension: doc.fileExtension)
        } catch {
            BarnHubLogger.error("Failed to write document temp file \(BarnHubLogger.errorSummary(error))")
            toast.show(appLocalized("Failed to open document", comment: "Error toast when a stored document can't be written out to preview or share"), isError: true)
            return nil
        }
    }
}
