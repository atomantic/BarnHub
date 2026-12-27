import SwiftUI
import SwiftData

struct FeedProductListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(Router.self) private var router

    @Query(sort: \FeedProduct.name) private var products: [FeedProduct]

    @State private var showDeleteConfirmation = false
    @State private var productToDelete: PendingDeletion?
    @State private var toast = ToastState()

    var body: some View {
        Group {
            if products.isEmpty {
                EmptyStateView(
                    icon: "leaf",
                    title: "No Feed Products",
                    subtitle: "Tap + to add grain, hay, supplements, and other feed products."
                )
            } else {
                List {
                    ForEach(products, id: \.persistentModelID) { product in
                        Button {
                            router.navigate(to: BarnRoute.feedProductEdit(product.persistentModelID))
                        } label: {
                            productRow(product)
                        }
                        .foregroundStyle(.primary)  // not .tint(.primary): a hierarchical tint can loop endlessly on Mac Catalyst
                        .contextMenu {
                            Button {
                                router.navigate(to: BarnRoute.feedProductEdit(product.persistentModelID))
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                confirmDeletion(of: product)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Delete", role: .destructive) {
                                confirmDeletion(of: product)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Feed Products")
        .inlineNavTitle()
        .prioritizedToolbarItem(.high, placement: .primaryAction) {
            Button {
                router.navigate(to: BarnRoute.feedProductEdit(nil))
            } label: {
                Label("New Feed Product", systemImage: "plus")
            }
            .modalBackground(isBlocked: showDeleteConfirmation)
        }
        .modalOverlay(isPresented: showDeleteConfirmation) {
            ConfirmationDialog(
                isPresented: $showDeleteConfirmation,
                title: "Delete Product",
                message: "Are you sure you want to delete \"\(productToDelete?.name ?? "this product")\"? Feed plan entries using this product will lose their product reference.",
                confirmTitle: "Delete",
                confirmRole: .destructive
            ) {
                defer { productToDelete = nil }
                guard let pending = productToDelete,
                      let product: FeedProduct = modelContext.existingModel(for: pending.id) else {
                    return
                }
                if modelContext.deleteWithLogging(product) {
                    toast.show(appLocalized("Product deleted", comment: "Confirmation after deleting a feed product"))
                } else {
                    toast.show(appLocalized("Failed to delete data"), isError: true)
                }
            }
        }
        .toast(toast)
    }

    private func confirmDeletion(of product: FeedProduct) {
        productToDelete = PendingDeletion(id: product.persistentModelID, name: product.name)
        showDeleteConfirmation = true
    }

    private func productRow(_ product: FeedProduct) -> some View {
        HStack(spacing: 12) {
            ThumbnailPhotoView(owner: product) { image in
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } placeholder: {
                Image(systemName: "leaf.fill")
                    .foregroundStyle(.barnGreen)
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .background(Color.barnGreen.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(product.name)
                    .font(.headline)
                if !product.brand.isEmpty {
                    Text(product.brand)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Text(product.defaultUnit.displayName)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
