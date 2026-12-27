import SwiftUI

struct SummaryCardRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let content: Content

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            content
        }
    }
}

struct SummaryCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: LocalizedStringKey
    let amount: Double
    let color: Color
    var icon: String? = nil

    var body: some View {
        if let icon {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .accessibilityHidden(true)
                    .font(.title3)
                    .foregroundStyle(color)
                Text(title)
                    .font(.caption)
                Text(amount.asCurrency)
                    .font(.subheadline)
                    .fontWeight(.bold)
                    .foregroundStyle(color)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.7)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .barnCard()
            .accessibilityElement(children: .combine)
        } else {
            VStack(spacing: 4) {
                Text(title)
                    .font(.caption)
                Text(amount.asCurrency)
                    .font(.headline)
                    .foregroundStyle(color)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background {
                color.opacity(0.1)
                    .background(Color.barnCardBackground)
                    .clipShape(.rect(cornerRadius: 10))
            }
            .accessibilityElement(children: .combine)
        }
    }
}
