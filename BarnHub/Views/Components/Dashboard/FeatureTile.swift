import SwiftUI

// MARK: - Feature Tile (iOS + macOS quick nav)

struct FeatureTile: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let icon: String
    let title: LocalizedStringKey
    let color: Color
    var badge: String? = nil
    var badgeColor: Color? = nil
    var badgeDetail: String? = nil
    var tag: String? = nil
    let action: () -> Void

    #if os(macOS)
    private var tileSpacing: CGFloat { 6 }
    private var tileRadius: CGFloat { 10 }
    private var tileIconFont: Font { .body }
    #else
    private var tileSpacing: CGFloat { 10 }
    private var tileRadius: CGFloat { 16 }
    private var tileIconFont: Font { .title }
    #endif

    var body: some View {
        Button(action: action) {
            VStack(spacing: tileSpacing) {
                sizedTile
                    .background {
                        RoundedRectangle(cornerRadius: tileRadius)
                            .fill(.barnCardBackground)
                            .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                    }

                Text(title)
                    .font(.caption.weight(.semibold))
                    .fontDesign(.rounded)
                    .foregroundStyle(.barnBrown)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.plain)
        .modifier(OptionalAccessibilityID(tag))
    }

    @ViewBuilder
    private var sizedTile: some View {
        #if os(macOS)
        tile.frame(minHeight: 72)
        #else
        if dynamicTypeSize.isAccessibilitySize {
            tile
        } else {
            tile.frame(maxHeight: .infinity)
                .aspectRatio(1, contentMode: .fit)
        }
        #endif
    }

    private var tile: some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(tileIconFont)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            if let badge {
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .fontDesign(.rounded)
                    .foregroundStyle(badgeColor ?? .secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.7)
            }
            if let badgeDetail {
                Text(badgeDetail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(dynamicTypeSize.isAccessibilitySize ? 8 : 0)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }
}

private struct OptionalAccessibilityID: ViewModifier {
    let id: String?
    init(_ id: String?) { self.id = id }
    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}
