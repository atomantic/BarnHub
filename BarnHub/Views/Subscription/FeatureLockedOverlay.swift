import SwiftUI

struct FeatureLockedOverlay: ViewModifier {
    func body(content: Content) -> some View {
        content
            .disabled(true)
            .accessibilityHidden(true)
            .overlay {
                ZStack {
                    Rectangle()
                        .fill(.ultraThinMaterial)

                    ProLockedMessage()
                }
            }
    }
}

extension View {
    func featureLockedOverlay() -> some View {
        modifier(FeatureLockedOverlay())
    }
}

/// The lock icon, pitch and View Plans button shown in place of a Pro feature.
struct ProLockedMessage: View {
    var subtitle: LocalizedStringKey = "Unlock full reports, client management, and more."
    @Environment(Router.self) private var router

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.title)
                .foregroundStyle(.barnGreen)
                .accessibilityHidden(true)

            Text("Upgrade to Pro")
                .font(.headline)

            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                router.navigate(to: SubscriptionRoute.paywall)
            } label: {
                Text("View Plans")
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(.barnGreenFill))
            }
            .buttonStyle(.plain)
        }
        .padding(24)
    }
}

/// Shows `content` only when the user has `feature` (or nothing is required),
/// and the upgrade view otherwise. Route destinations wrap their screens in it,
/// so a Pro screen stays locked however it was reached.
struct ProGated<Content: View>: View {
    let feature: ProFeature?
    @ViewBuilder let content: Content
    @Environment(StoreService.self) private var storeService

    var body: some View {
        if let feature, !FeatureGate.isUnlocked(feature, isPro: storeService.isPro) {
            switch feature {
            case .clients:
                ClientsUpgradeView()
            case .invoices:
                lockedScreen(title: "Invoices", subtitle: "Create and manage client invoices with BarnHub Pro.")
            case .documents:
                lockedScreen(title: "Documents", subtitle: "Keep contracts, documents, and photos on file with BarnHub Pro.")
            }
        } else {
            content
        }
    }

    private func lockedScreen(title: LocalizedStringKey, subtitle: LocalizedStringKey) -> some View {
        CenteredScrollView {
            ProLockedMessage(subtitle: subtitle)
        }
        .background(Color.barnOffWhite)
        .navigationTitle(title)
        .inlineNavTitle()
    }
}

/// Centers `content` when it fits and scrolls it when it doesn't (compact
/// heights, large text), capped to a readable width on wide screens.
struct CenteredScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                content
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }
}
