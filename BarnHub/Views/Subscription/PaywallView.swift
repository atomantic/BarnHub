import SwiftUI
import StoreKit

/// What buying a plan commits to, which decides the purchase screens' wording.
enum ProPlanKind: Equatable {
    case lifetime, freeTrial, subscription

    init(productID: String, trialEligibleIDs: Set<String>) {
        if productID == StoreService.lifetimeID {
            self = .lifetime
        } else {
            self = trialEligibleIDs.contains(productID) ? .freeTrial : .subscription
        }
    }

    var purchaseLabel: String {
        switch self {
        case .lifetime: return appLocalized("Buy Lifetime", comment: "Purchase button for the one-time plan")
        case .freeTrial: return appLocalized("Start 7-day Free Trial", comment: "Purchase button when the free trial is available")
        case .subscription: return appLocalized("Subscribe Now", comment: "Purchase button for a subscription without a trial")
        }
    }
}

/// Terms of Use and Privacy Policy, required beside every purchase button.
struct ProLegalLinks: View {
    var body: some View {
        HStack(spacing: 16) {
            Link("Terms of Use (EULA)", destination: .termsOfUse)
            Link("Privacy Policy", destination: .privacyPolicy)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct PaywallView: View {
    @Environment(StoreService.self) private var storeService
    @Environment(\.dismiss) private var dismiss

    @State private var selectedProduct: Product?
    @State private var trialEligibleIDs: Set<String> = []
    @State private var toast = ToastState()
    @State private var dismissAfterToast = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                if storeService.isPro {
                    ownedSection
                    featureComparison
                } else {
                    headerSection
                    featureComparison
                    planCards
                    purchaseButton
                    restoreButton
                    subscriptionDisclosure
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("BarnHub Pro")
        .inlineNavTitle()
        .toast(toast)
        // Cancelled if the view goes away first, so it can't dismiss twice.
        .task(id: dismissAfterToast) {
            guard dismissAfterToast else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            dismiss()
        }
        .task {
            if storeService.products.isEmpty {
                await storeService.loadProducts()
            }
        }
        // Runs again when a retry loads the products.
        .task(id: storeService.products.map(\.id)) {
            if selectedProduct == nil {
                selectedProduct = storeService.annualProduct ?? storeService.lifetimeProduct ?? storeService.monthlyProduct
            }
            trialEligibleIDs = await storeService.trialEligibleProductIDs()
        }
    }

    private var ownedSection: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.largeTitle)
                .foregroundStyle(.barnGreen)
                .accessibilityHidden(true)

            Text("You have BarnHub Pro")
                .font(.title.weight(.bold))
                .multilineTextAlignment(.center)

            Text("All Pro features are unlocked.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 16)
    }

    private func trialBadge(_ product: Product) -> LocalizedStringKey? {
        trialEligibleIDs.contains(product.id) ? "7-day free trial" : nil
    }

    private var headerSection: some View {
        VStack(spacing: 12) {
            Image(systemName: "star.circle.fill")
                .font(.largeTitle)
                .foregroundStyle(.barnGreen)
                .accessibilityHidden(true)

            Text("Upgrade to Pro")
                .font(.title.weight(.bold))

            Text("Unlock the full power of BarnHub for your barn business.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 16)
    }

    private var featureComparison: some View {
        VStack(spacing: 0) {
            comparisonHeader
            comparisonRow("Unlimited Horses", free: true, pro: true)
            comparisonRow("Vet & Farrier Records", free: true, pro: true)
            comparisonRow("Reminders & Supplies", free: true, pro: true)
            comparisonRow("Basic Accounting", free: true, pro: true)
            comparisonRow("Client Management", free: false, pro: true)
            comparisonRow("Client Billing", free: false, pro: true)
            comparisonRow("Contracts & Documents", free: false, pro: true)
            comparisonRow("Full Reports", free: false, pro: true)
            comparisonRow("Data Import/Export", free: true, pro: true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.systemBackground)
                .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
        )
    }

    private var comparisonHeader: some View {
        HStack {
            Text("Feature")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
            column("Free") { columnTitle("Free") }
            column("Pro") { columnTitle("Pro").foregroundStyle(.barnGreen) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.secondarySystemBackground)
    }

    private func comparisonRow(_ feature: LocalizedStringKey, free: Bool, pro: Bool) -> some View {
        VStack(spacing: 0) {
            // Above each row, so the table doesn't end with a divider.
            Divider()
            HStack {
                Text(feature)
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                column("Free") { checkOrX(free) }
                column("Pro") { checkOrX(pro) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    /// A Free/Pro table cell. The hidden title sizes it, so the header and every
    /// row get the same width in any language and text size.
    private func column<Cell: View>(_ title: LocalizedStringKey, @ViewBuilder cell: () -> Cell) -> some View {
        ZStack {
            columnTitle(title)
                .hidden()
                .accessibilityHidden(true)
            cell()
        }
        .frame(minWidth: 68)
    }

    private func columnTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            // Larger sizes would leave no room for the feature names.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .fixedSize()
    }

    private func checkOrX(_ available: Bool) -> some View {
        Image(systemName: available ? "checkmark.circle.fill" : "xmark.circle")
            .foregroundStyle(available ? .barnGreen : .secondary.opacity(0.4))
            .font(.subheadline)
            .accessibilityLabel(available ? "Included" : "Not included")
    }

    private var productsLoaded: Bool {
        !storeService.products.isEmpty
    }

    private var planCards: some View {
        VStack(spacing: 12) {
            if productsLoaded {
                if let monthly = storeService.monthlyProduct {
                    planCard(
                        product: monthly,
                        title: "Monthly",
                        subtitle: monthly.displayPrice + appLocalized("/month"),
                        badge: trialBadge(monthly)
                    )
                }
                if let annual = storeService.annualProduct {
                    planCard(
                        product: annual,
                        title: "Annual",
                        subtitle: annual.displayPrice + appLocalized("/year"),
                        badge: trialBadge(annual) ?? "Best value"
                    )
                }
                if let lifetime = storeService.lifetimeProduct {
                    planCard(
                        product: lifetime,
                        title: "Lifetime",
                        subtitle: lifetime.displayPrice + appLocalized(" once"),
                        badge: "One-time purchase"
                    )
                }
            } else if storeService.productsLoadFailed {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Unable to load subscription plans")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("Try Again") {
                        Task { await storeService.loadProducts() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.barnGreen)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading plans...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            }
        }
    }

    private func planCard(product: Product, title: LocalizedStringKey, subtitle: String, badge: LocalizedStringKey? = nil) -> some View {
        let isSelected = selectedProduct?.id == product.id
        return Button { selectedProduct = product } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.headline)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.orange))
                        }
                    }
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? .barnGreen : .secondary)
                    .font(.title3)
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isSelected ? Color.barnGreen : Color.secondary.opacity(0.3), lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(storeService.isBusy)
    }

    private var canPurchase: Bool {
        selectedProduct != nil && !storeService.isBusy
    }

    private var purchaseLabel: String {
        guard let selectedProduct else { return ProPlanKind.subscription.purchaseLabel }
        return ProPlanKind(productID: selectedProduct.id, trialEligibleIDs: trialEligibleIDs).purchaseLabel
    }

    private var purchaseButton: some View {
        Button {
            Task { await handlePurchase() }
        } label: {
            Group {
                if storeService.purchaseInProgress {
                    ProgressView()
                        .tint(.white)
                } else {
                    Text(purchaseLabel)
                        .fontWeight(.semibold)
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.barnGreenFill.opacity(canPurchase ? 1 : 0.4))
            )
        }
        .buttonStyle(.plain)
        .disabled(!canPurchase)
    }

    private var restoreButton: some View {
        Button {
            Task { await handleRestore() }
        } label: {
            Text("Restore Purchases")
                .font(.subheadline)
                .foregroundStyle(.barnGreen)
        }
        .disabled(storeService.isBusy)
    }

    private var subscriptionDisclosure: some View {
        VStack(spacing: 8) {
            Text("Payment will be charged to your Apple ID account at confirmation of purchase. Subscriptions automatically renew unless canceled at least 24 hours before the end of the current period. The Lifetime option is a one-time purchase that unlocks Pro features permanently. You can manage subscriptions in your App Store account settings.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            ProLegalLinks()
        }
    }

    @MainActor
    private func handlePurchase() async {
        guard let product = selectedProduct else { return }
        switch await storeService.purchase(product) {
        case .purchased:
            showToastAndDismiss(appLocalized("Welcome to BarnHub Pro!", comment: "Purchase succeeded"))
        case .cancelled:
            break
        case .pending:
            toast.show(appLocalized("Your purchase is waiting for approval.", comment: "Purchase pending, e.g. Ask to Buy"))
        case .failed:
            toast.show(appLocalized("Purchase didn't complete", comment: "Purchase failed"), isError: true)
        }
    }

    @MainActor
    private func handleRestore() async {
        guard let restored = await storeService.restorePurchases() else { return }
        if restored {
            showToastAndDismiss(appLocalized("Pro restored!", comment: "Restore purchases succeeded"))
        } else {
            toast.show(appLocalized("No active subscription found", comment: "Restore purchases found nothing"), isError: true)
        }
    }

    private func showToastAndDismiss(_ message: String) {
        toast.show(message)
        dismissAfterToast = true
    }
}
