import SwiftUI
import SwiftData
import PhotosUI

struct FeedProductEditView: View {
    let productID: PersistentIdentifier?
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var brand = ""
    @State private var notes = ""
    @State private var defaultUnit: FeedUnit = .scoops
    @State private var photo = PhotoDraft()
    @State private var didLoad = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var showCamera = false
    @State private var showDeleteConfirmation = false
    @State private var toast = ToastState()

    private var isNew: Bool { productID == nil }
    private var existingProduct: FeedProduct? { modelContext.existingModel(for: productID) }
    /// Editing a record that was deleted meanwhile (here or on another device).
    private var wasDeletedElsewhere: Bool { modelContext.isDeletedRecord(productID, as: FeedProduct.self) }

    var body: some View {
        let hasPhoto = photo.data != nil
        Form {
            Section {
                VStack(spacing: 12) {
                    if hasPhoto {
                        CachedPhotoView(data: photo.data, maxPixelSize: 360) { image in
                            image
                                .resizable()
                                .scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.15)
                        }
                        .frame(width: 120, height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        Image(systemName: "leaf.circle.fill")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 120, height: 120)
                            .foregroundStyle(.secondary.opacity(0.4))
                    }

                    HStack(spacing: 16) {
                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            Label(hasPhoto ? "Change Photo" : "Add Photo", systemImage: "photo")
                                .font(.subheadline)
                        }

                        #if os(iOS)
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            Button {
                                showCamera = true
                            } label: {
                                Label("Camera", systemImage: "camera")
                                    .font(.subheadline)
                            }
                        }
                        #endif

                        if hasPhoto {
                            Button(role: .destructive) {
                                withAnimation {
                                    photo.remove()
                                    selectedPhoto = nil
                                }
                            } label: {
                                Label("Remove", systemImage: "trash")
                                    .font(.subheadline)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            Section("Product Info") {
                TextField("Name", text: $name)
                TextField("Brand", text: $brand)
                Picker("Default Unit", selection: $defaultUnit) {
                    ForEach(FeedUnit.allCases) { u in
                        Text(u.displayName).tag(u)
                    }
                }
            }

            Section("Notes") {
                TextEditor(text: $notes)
                    .frame(minHeight: 60)
            }

            if !isNew && !wasDeletedElsewhere {
                Section {
                    Button("Delete Product", role: .destructive) {
                        showDeleteConfirmation = true
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle(isNew ? "New Feed Product" : "Edit Product")
        .toolbar {
            // In the bar rather than at the bottom of the form, so it's always
            // reachable and sits next to Cancel when the form opens as a sheet.
            ToolbarItem(placement: .pinnedConfirmation) {
                Button(isNew ? "Add" : "Save") { save() }
                    .disabled(photo.isLoading || selectedPhoto != nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .modalBackground(isBlocked: (wasDeletedElsewhere && !toast.isClosing) || (showDeleteConfirmation && existingProduct != nil))
            }
        }
        .inlineNavTitle()
        .modalOverlay(isPresented: showDeleteConfirmation && existingProduct != nil) {
            if let product = existingProduct {
                ConfirmationDialog(
                    isPresented: $showDeleteConfirmation,
                    title: "Delete Product",
                    message: "Are you sure you want to delete \"\(product.name)\"? Feed plan entries using this product will lose their product reference.",
                    confirmTitle: "Delete",
                    confirmRole: .destructive,
                    onConfirm: deleteRecord
                )
            }
        }
        .deletedRecordNotice(wasDeletedElsewhere && !toast.isClosing)
        .toast(toast)
        .task { loadExisting() }
        .onChange(of: selectedPhoto) { _, newItem in
            guard let newItem else { return }
            selectedPhoto = nil
            photo.replace {
                guard let data = try? await newItem.loadTransferable(type: Data.self), !Task.isCancelled else { return nil }
                return await ImageProcessing.processPhoto(from: data)
            } onFailure: {
                toast.show(appLocalized("Failed to load photo", comment: "Photo loading error"), isError: true)
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showCamera) {
            CameraView { capture in
                photo.replace {
                    await ImageProcessing.processPhoto(from: capture.image, orientation: capture.orientation)
                } onFailure: {
                    toast.show(appLocalized("Failed to load photo", comment: "Photo loading error"), isError: true)
                }
            }
        }
        #endif
        .onDisappear { photo.cancel() }
    }

    private func loadExisting() {
        guard !didLoad else { return }
        didLoad = true
        guard let product = existingProduct else { return }
        name = product.name
        brand = product.brand
        notes = product.notes
        defaultUnit = product.defaultUnit
        photo.load(product.photoData)
    }

    private func deleteRecord() {
        guard let product = existingProduct,
              modelContext.prepareForEdit(reportingTo: toast) else { return }
        modelContext.delete(product)
        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.showAndDismiss(appLocalized("Product deleted", comment: "Confirmation after deleting the record"), dismiss: dismiss)
    }

    private func save() {
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        // Never insert a replacement for a record deleted while the form was open.
        guard !wasDeletedElsewhere else {
            toast.showAndDismiss(appLocalized("This item was deleted", comment: "Toast when saving a record that was deleted elsewhere"), isError: true, dismiss: dismiss)
            return
        }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty else { return }

        if let product = existingProduct {
            product.name = trimmedName
            product.brand = brand
            product.notes = notes
            product.defaultUnit = defaultUnit
            photo.apply(to: product)
            BarnHubLogger.info("Updating feed product")
        } else {
            let product = FeedProduct(
                name: trimmedName,
                brand: brand,
                notes: notes,
                defaultUnit: defaultUnit
            )
            photo.apply(to: product)
            modelContext.insert(product)
            BarnHubLogger.info("Creating feed product")
        }

        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.showAndDismiss(
            isNew ? appLocalized("Product added") : appLocalized("Product updated"),
            dismiss: dismiss
        )
    }
}
