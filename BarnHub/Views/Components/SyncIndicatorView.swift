import SwiftUI

struct SyncIndicatorView: View {
    @Environment(SyncMonitor.self) private var syncMonitor
    /// White icon for a transparent bar over the green Home header (iOS before 26;
    /// Liquid Glass bars use the system colors instead).
    var onBrandHeader = false
    var isDecorative = false

    var body: some View {
        Image(systemName: syncMonitor.status.icon)
            .font(.subheadline)
            .foregroundStyle(onBrandHeader ? Color.white : Color.primary)
            .symbolEffect(.pulse, isActive: syncMonitor.status == .syncing)
            .accessibilityLabel(syncMonitor.status.label)
            .accessibilityHidden(isDecorative)
            #if os(macOS)
            .padding(.leading, 4)
            #endif
    }
}
