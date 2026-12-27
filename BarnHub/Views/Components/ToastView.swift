import SwiftUI

struct ToastView: View {
    let message: String
    var isError: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .accessibilityHidden(true)
            Text(message)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .fontWeight(.medium)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(isError ? Color.barnErrorFill : Color.barnGreenFill)
        )
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }
}

#Preview {
    VStack(spacing: 20) {
        ToastView(message: "Saved successfully")
        ToastView(message: "Something went wrong", isError: true)
    }
}
