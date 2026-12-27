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
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Delete", role: .destructive) {
                                productToDelete = PendingDeletion(id: product.persistentModelID, name: product.name)
                                showDeleteConfirmation = true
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
        }
        .overlay {
            ConfirmationDialog(
                isPresented: $showDeleteConfirmation,
                title: "Delete Product",
                message: "Are you sure you want to delete \"\(productToDelete?.name ?? "this product")\"? Feed plan entries using this product will lose their product reference.",
                confirmTitle: "Delete",
                confirmRole: .destructive
            ) {
                guard let pending = productToDelete,
                      let product: FeedProduct = modelContext.existingModel(for: pending.id) else {
                    productToDelete = nil
                    return
                }
                if modelContext.deleteWithLogging(product) {
                    toast.show(appLocalized("Product deleted"))
                } else {
                    toast.show(appLocalized("Failed to delete data"), isError: true)
                }
                productToDelete = nil
            }
        }
        .toast(toast)
    }

    private func productRow(_ product: FeedProduct) -> some View {
        HStack(spacing: 12) {
            CachedPhotoView(data: product.thumbnailData) { image in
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
            .backfillsThumbnail(for: product)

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
