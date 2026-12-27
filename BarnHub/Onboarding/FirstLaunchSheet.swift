import SwiftUI
import SwiftData
import StoreKit

/// Multi-page introductory sheet shown the first time the app is launched.
/// - `welcome`: brand privacy promise (no accounts, iCloud sync, export anytime)
/// - `notification`: primes the notification permission so it never fires cold
/// - `firstHorse`: captures the user's first horse (honest value-delivery)
/// - `hasClients`: routes to Pro offer if the user manages clients
/// - `proOffer`: compact paywall; its wording follows the selected plan
/// On first launch `interactiveDismissDisabled` blocks swipe-to-dismiss so
/// `hasCompletedFirstLaunch` is only set via an explicit button press. A replay
/// from Settings (`isReplay`) can be closed from any page.
struct FirstLaunchSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(NotificationService.self) private var notificationService
    @Environment(StoreService.self) private var storeService
    @Environment(\.dismiss) private var dismiss
    @AppStorage("net.shadowpuppet.BarnBook.hasCompletedFirstLaunch") private var hasCompletedFirstLaunch = false

    var isReplay = false

    private enum Page: Int { case welcome, notification, firstHorse, hasClients, proOffer }
    @State private var page: Page = .welcome

    private enum Field { case horseName, horseBreed }
    @FocusState private var focusedField: Field?

    @ScaledMetric(relativeTo: .largeTitle) private var heroIconSize: CGFloat = 56
    @ScaledMetric(relativeTo: .subheadline) private var bulletIconSize: CGFloat = 20
    @ScaledMetric(relativeTo: .subheadline) private var bulletIconWidth: CGFloat = 28

    @State private var horseName = ""
    @State private var horseBreed = ""
    /// The horse this run added, so going Back edits it instead of adding another.
    @State private var addedHorseID: PersistentIdentifier?
    @State private var trialEligibleIDs: Set<String> = []
    @State private var selectedProduct: Product?
    @State private var isRequestingNotifications = false
    @State private var toast = ToastState()
    @State private var completeAfterToast = false

    var body: some View {
        VStack(spacing: 0) {
            header

            ScrollView {
                VStack(spacing: 20) {
                    switch page {
                    case .welcome: welcomePage
                    case .notification: notificationPage
                    case .firstHorse: firstHorsePage
                    case .hasClients: hasClientsPage
                    case .proOffer: proOfferPage
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }

            footer
        }
        .background(Color.systemBackground)
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 620)
        #endif
        .interactiveDismissDisabled(!isReplay)
        .toast(toast)
        .task {
            if storeService.products.isEmpty {
                await storeService.loadProducts()
            }
        }
        // Also covers a "Try Again" that loads the products later.
        .task(id: storeService.products.map(\.id)) {
            if selectedProduct == nil {
                selectedProduct = storeService.annualProduct ?? storeService.lifetimeProduct ?? storeService.monthlyProduct
            }
            trialEligibleIDs = await storeService.trialEligibleProductIDs()
        }
        // Cancelled if "Maybe later" closes the sheet first.
        .task(id: completeAfterToast) {
            guard completeAfterToast else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            complete()
        }
    }

    private var header: some View {
        ZStack {
            stepIndicator
            HStack {
                if page != .welcome {
                    Button {
                        if let previous = Page(rawValue: page.rawValue - 1) { show(previous) }
                    } label: {
                        Label(appLocalized("Back", comment: "Returns to the previous welcome screen"), systemImage: "chevron.backward")
                    }
                    .disabled(completeAfterToast)
                }
                Spacer()
                if isReplay {
                    Button(appLocalized("Close")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .foregroundStyle(.barnGreen)
        // Larger sizes would push Back and Close into the step dots.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var stepIndicator: some View {
        // The Pro offer is a fifth step only for those who get there.
        let count = page == .proOffer ? 5 : 4
        return HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(index == page.rawValue ? Color.barnGreen : Color.secondary.opacity(0.3))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(appLocalized("Step \(page.rawValue + 1) of \(count)", comment: "Welcome screens progress"))
    }

    @ViewBuilder
    private var welcomePage: some View {
        Image(systemName: "house.fill")
            .font(.system(size: heroIconSize))
            .foregroundStyle(.barnGreen)
            .padding(.top, 16)
            .accessibilityHidden(true)

        Text(appLocalized("Welcome to BarnHub"))
            .font(.title).fontWeight(.bold)
            .multilineTextAlignment(.center)

        Text(appLocalized("Your barn, in your pocket — and your iCloud."))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal)

        VStack(alignment: .leading, spacing: 16) {
            privacyBullet(
                icon: "lock.shield.fill",
                title: appLocalized("Private by design"),
                detail: appLocalized("No accounts, no servers, no telemetry. Your horse and client data is yours alone.")
            )
            privacyBullet(
                icon: "icloud.fill",
                title: appLocalized("Synced through your iCloud"),
                detail: appLocalized("Encrypted by Apple and shared only with your other Apple devices — your iPhone, iPad, and Mac stay in sync automatically.")
            )
            privacyBullet(
                icon: "square.and.arrow.up",
                title: appLocalized("Export anytime"),
                detail: appLocalized("Take your data with you. It never leaves your devices unless you explicitly share it.")
            )
        }
        .padding(.top, 8)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var notificationPage: some View {
        Image(systemName: "bell.badge.fill")
            .font(.system(size: heroIconSize))
            .foregroundStyle(.barnGreen)
            .padding(.top, 16)
            .accessibilityHidden(true)

        Text(appLocalized("Stay on top of the barn"))
            .font(.title).fontWeight(.bold)
            .multilineTextAlignment(.center)

        Text(appLocalized("BarnHub can quietly remind you about what's coming up."))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal)

        VStack(alignment: .leading, spacing: 16) {
            privacyBullet(
                icon: "stethoscope",
                title: appLocalized("Vet, farrier & dentist visits"),
                detail: appLocalized("Get a heads-up before each scheduled appointment so nothing slips.")
            )
            privacyBullet(
                icon: "checklist",
                title: appLocalized("Reminders & lessons"),
                detail: appLocalized("A small nudge for the day's chores, lessons, and overdue tasks.")
            )
            privacyBullet(
                icon: "lock.fill",
                title: appLocalized("Stays on your device"),
                detail: appLocalized("Reminders are scheduled directly on your device. Nothing leaves it.")
            )
        }
        .padding(.top, 8)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var firstHorsePage: some View {
        Image(systemName: "figure.equestrian.sports")
            .font(.system(size: heroIconSize))
            .foregroundStyle(.barnGreen)
            .padding(.top, 16)
            .accessibilityHidden(true)

        Text(appLocalized("Meet your first horse"))
            .font(.title).fontWeight(.bold)
            .multilineTextAlignment(.center)

        Text(appLocalized("Add one now so your barn isn't empty. You can add more — and edit this one — anytime."))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal)

        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(appLocalized("Name"))
                    .font(.caption).foregroundStyle(.secondary)
                TextField(appLocalized("e.g. Starfire"), text: $horseName)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .horseName)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .horseBreed }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(appLocalized("Breed (optional)"))
                    .font(.caption).foregroundStyle(.secondary)
                TextField(appLocalized("e.g. Thoroughbred"), text: $horseBreed)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .horseBreed)
                    .submitLabel(.done)
                    .onSubmit {
                        focusedField = nil
                        saveHorseAndContinue()
                    }
            }
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private var hasClientsPage: some View {
        Image(systemName: "person.2.fill")
            .font(.system(size: heroIconSize))
            .foregroundStyle(.barnGreen)
            .padding(.top, 16)
            .accessibilityHidden(true)

        Text(appLocalized("Do you manage clients?"))
            .font(.title).fontWeight(.bold)
            .multilineTextAlignment(.center)

        Text(appLocalized("If you board horses for others, teach lessons, or invoice clients, BarnHub Pro unlocks the client tools."))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal)

        VStack(alignment: .leading, spacing: 16) {
            privacyBullet(
                icon: "person.crop.circle.badge.checkmark",
                title: appLocalized("Client profiles & horses"),
                detail: appLocalized("Link horses to clients, track contact info, and see everything in one place.")
            )
            privacyBullet(
                icon: "doc.text.fill",
                title: appLocalized("Contracts & invoices"),
                detail: appLocalized("Generate PDFs for boarding agreements and bill clients from your accounting.")
            )
            privacyBullet(
                icon: "chart.bar.fill",
                title: appLocalized("Full reports"),
                detail: appLocalized(
                    "Monthly income and expense trends plus category breakdowns.",
                    comment: "Onboarding description of the Full Reports feature in BarnHub Pro."
                )
            )
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private var proOfferPage: some View {
        Image(systemName: "star.circle.fill")
            .font(.system(size: heroIconSize))
            .foregroundStyle(.barnGreen)
            .padding(.top, 16)
            .accessibilityHidden(true)

        Text(offerTitle)
            .font(.title).fontWeight(.bold)
            .multilineTextAlignment(.center)

        VStack(spacing: 6) {
            Text(appLocalized("Full access to clients, contracts, invoices, and reports."))
            if selectedPlan == .freeTrial {
                Text(appLocalized("Cancel anytime during the trial."))
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal)

        VStack(spacing: 10) {
            if storeService.products.isEmpty {
                if storeService.productsLoadFailed {
                    Text(appLocalized("Unable to load subscription plans"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button(appLocalized("Try Again")) {
                        Task { await storeService.loadProducts() }
                    }
                    .foregroundStyle(.barnGreen)
                } else {
                    ProgressView().padding(.vertical, 16)
                }
            } else {
                if let monthly = storeService.monthlyProduct {
                    planCard(product: monthly, title: appLocalized("Monthly"),
                             subtitle: monthly.displayPrice + appLocalized("/month"),
                             badge: trialBadge(monthly))
                }
                if let annual = storeService.annualProduct {
                    planCard(product: annual, title: appLocalized("Annual"),
                             subtitle: annual.displayPrice + appLocalized("/year"),
                             badge: trialBadge(annual) ?? appLocalized("Best value"))
                }
                if let lifetime = storeService.lifetimeProduct {
                    planCard(product: lifetime, title: appLocalized("Lifetime"),
                             subtitle: lifetime.displayPrice + appLocalized(" once"),
                             badge: appLocalized("One-time purchase"))
                }
            }
        }
        .padding(.top, 8)

        Button {
            Task { await handleRestore() }
        } label: {
            Text(appLocalized("Restore Purchases"))
                .font(.subheadline)
                .foregroundStyle(.barnGreen)
        }
        .disabled(storeService.isBusy || completeAfterToast)

        VStack(spacing: 8) {
            if let selectedPlan {
                Text(disclosure(for: selectedPlan))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            ProLegalLinks()
        }
    }

    /// Nil until a plan is selected.
    private var selectedPlan: ProPlanKind? {
        selectedProduct.map { ProPlanKind(productID: $0.id, trialEligibleIDs: trialEligibleIDs) }
    }

    private var offerTitle: String {
        selectedPlan == .freeTrial
            ? appLocalized("Try BarnHub Pro free for 7 days")
            : appLocalized("Upgrade to Pro", comment: "Pro offer headline without a free trial")
    }

    private func disclosure(for plan: ProPlanKind) -> String {
        plan == .lifetime
            ? appLocalized("One-time purchase that unlocks Pro features permanently. Nothing renews.", comment: "Disclosure for the Lifetime plan")
            : appLocalized("Auto-renews unless cancelled. Manage in App Store settings.")
    }

    private func trialBadge(_ product: Product) -> String? {
        trialEligibleIDs.contains(product.id) ? appLocalized("7-day free trial") : nil
    }

    @ViewBuilder
    private func planCard(product: Product, title: String, subtitle: String, badge: String?) -> some View {
        let isSelected = selectedProduct?.id == product.id
        Button { selectedProduct = product } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(title).font(.headline)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.orange))
                        }
                    }
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? .barnGreen : .secondary)
                    .font(.title3)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isSelected ? Color.barnGreen : Color.secondary.opacity(0.3), lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(storeService.isBusy)
    }

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: 12) {
            Divider()

            switch page {
            case .welcome:
                primaryButton(appLocalized("Continue")) {
                    show(.notification)
                }

            case .notification:
                VStack(spacing: 8) {
                    primaryButton(appLocalized("Turn on reminders")) {
                        guard !isRequestingNotifications else { return }
                        isRequestingNotifications = true
                        Task {
                            defer { isRequestingNotifications = false }
                            await notificationService.requestAuthorization()
                            // The macOS prompt is non-modal, so the user may have moved on.
                            guard page == .notification else { return }
                            show(.firstHorse)
                        }
                    }
                    .disabled(isRequestingNotifications)
                    Button(appLocalized("Not now")) {
                        show(.firstHorse)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
                .padding(.horizontal, 24)

            case .firstHorse:
                VStack(spacing: 8) {
                    primaryButton(addedHorseID == nil ? appLocalized("Add Horse") : appLocalized("Continue")) {
                        saveHorseAndContinue()
                    }
                    .disabled(horseName.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button(appLocalized("Skip")) {
                        show(.hasClients)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
                .padding(.horizontal, 24)

            case .hasClients:
                VStack(spacing: 8) {
                    primaryButton(appLocalized("Yes, I manage clients")) {
                        if storeService.isPro {
                            complete()
                        } else {
                            show(.proOffer)
                        }
                    }
                    Button(appLocalized("No, just my own horses")) {
                        complete()
                    }
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
                .padding(.horizontal, 24)

            case .proOffer:
                VStack(spacing: 8) {
                    primaryButton(purchaseLabel) {
                        Task { await handlePurchase() }
                    }
                    .disabled(selectedProduct == nil || storeService.isBusy || completeAfterToast)
                    Button(appLocalized("Maybe later")) {
                        complete()
                    }
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
                .padding(.horizontal, 24)
            }
        }
        .padding(.bottom, 16)
        .padding(.top, 8)
    }

    private var purchaseLabel: String {
        if storeService.purchaseInProgress { return appLocalized("Starting…") }
        return (selectedPlan ?? .subscription).purchaseLabel
    }

    @ViewBuilder
    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if storeService.purchaseInProgress && page == .proOffer {
                    ProgressView().tint(.white)
                } else {
                    Text(title).font(.headline)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(.borderedProminent)
        .tint(.barnGreenFill)
        .padding(.horizontal, page == .welcome ? 24 : 0)
    }

    private func show(_ newPage: Page) {
        withAnimation(.easeInOut(duration: 0.25)) { page = newPage }
    }

    /// Does nothing without a name, so a keyboard Done can call it too.
    private func saveHorseAndContinue() {
        guard let id = Self.saveFirstHorse(
            addedHorseID, name: horseName, breed: horseBreed, in: modelContext, toast: toast
        ) else { return }
        addedHorseID = id
        show(.hasClients)
    }

    /// Adds the onboarding horse, or updates the one `existingID` names. Returns its
    /// ID, or nil when there's no name or the save failed.
    static func saveFirstHorse(
        _ existingID: PersistentIdentifier?,
        name: String,
        breed: String,
        in context: ModelContext,
        toast: ToastState
    ) -> PersistentIdentifier? {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let trimmedBreed = breed.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty, context.prepareForEdit(reportingTo: toast) else { return nil }
        // Another device may have deleted it meanwhile; then add it again.
        let existing: Horse? = context.isDeletedRecord(existingID, as: Horse.self)
            ? nil : context.existingModel(for: existingID)
        let horse: Horse
        if let existing {
            existing.name = trimmedName
            existing.breed = trimmedBreed
            horse = existing
        } else {
            horse = Horse(name: trimmedName, breed: trimmedBreed)
            context.insert(horse)
        }
        guard context.saveEdit(reportingTo: toast) else { return nil }
        BarnHubLogger.success("First horse saved during onboarding")
        return horse.persistentModelID
    }

    @MainActor
    private func handlePurchase() async {
        guard let product = selectedProduct else { return }
        switch await storeService.purchase(product) {
        case .purchased:
            toast.show(appLocalized("Welcome to BarnHub Pro!", comment: "Purchase succeeded"))
            completeAfterToast = true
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
            toast.show(appLocalized("Pro restored!", comment: "Restore purchases succeeded"))
            completeAfterToast = true
        } else {
            toast.show(appLocalized("No active subscription found", comment: "Restore purchases found nothing"), isError: true)
        }
    }

    @ViewBuilder
    private func privacyBullet(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: bulletIconSize))
                .foregroundStyle(.barnGreen)
                .frame(width: bulletIconWidth, alignment: .center)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline).fontWeight(.semibold)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func complete() {
        hasCompletedFirstLaunch = true
        dismiss()
    }
}
