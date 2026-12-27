import SwiftUI

#if os(macOS)
@MainActor
final class BarnHubMacAppDelegate: NSObject, NSApplicationDelegate {
    static var reopenWindow: (() -> Void)?

    nonisolated func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        // Settings can be visible while the main window is closed.
        guard Self.reopenWindow != nil else { return true }
        DispatchQueue.main.async { Self.showOrCreateMainWindow() }
        return false
    }

    private static func showOrCreateMainWindow() {
        reopenWindow?()
        NSApp.activate()
    }
}
#endif
