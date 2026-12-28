import SwiftUI
import SwiftData

@Observable
final class ToastState {
    var isPresented = false
    private(set) var isClosing = false
    var message = ""
    var isError = false
    /// Bumped by every `show`, so each toast gets its own auto-hide timer.
    private(set) var presentationID = 0

    @ObservationIgnored private var closeTask: Task<Void, Never>?
    /// Set from `closeAfterToast` until the close has run.
    @ObservationIgnored private var pendingFallback: (@MainActor () -> Void)?

    /// Closes the form sheet this toast lives in, when it lives in one. Set by
    /// `.toast(_:)` from the environment (see `FormSheet`).
    @ObservationIgnored var closeFormSheet: (() -> Void)?

    func show(_ message: String, isError: Bool = false) {
        self.message = message
        self.isError = isError
        self.isPresented = true
        presentationID += 1
    }

    static let errorDuration: Duration = .seconds(4)

    static func autoHideDuration(isError: Bool) -> Duration {
        isError ? errorDuration : .seconds(2)
    }

    var autoHideDuration: Duration {
        Self.autoHideDuration(isError: isError)
    }

    /// Hides the toast after `duration`, unless cancelled first: a newer toast
    /// cancels the previous one's timer and must stay up.
    @MainActor
    func autoHide(after duration: Duration? = nil) async {
        guard isPresented else { return }
        do {
            try await Task.sleep(for: duration ?? autoHideDuration)
        } catch {
            return
        }
        isPresented = false
    }

    @MainActor
    func showAndDismiss(_ message: String, isError: Bool = false, dismiss: DismissAction) {
        show(message, isError: isError)
        closeAfterToast { dismiss() }
    }

    /// Closes the form once the toast has had a moment. In a form sheet this closes
    /// the sheet itself: the form's DismissAction doesn't reliably close it on macOS,
    /// which left Save needing Cancel. Elsewhere (a pushed form) it calls `fallback`.
    @MainActor
    func closeAfterToast(fallback: @escaping @MainActor () -> Void) {
        guard !isClosing else { return }
        isClosing = true
        pendingFallback = fallback
        resumePendingClose()
    }

    /// Stops a close that hasn't run yet because the form left the screen, so it
    /// can't act on whatever is shown next.
    @MainActor
    func cancelPendingClose() {
        closeTask?.cancel()
        closeTask = nil
    }

    /// Restarts a cancelled close if the same form comes back (a tab switch, say),
    /// which would otherwise stay disabled.
    @MainActor
    func resumePendingClose() {
        guard closeTask == nil, let fallback = pendingFallback else { return }
        let delay = isError ? Self.errorDuration : .seconds(0.5)
        closeTask = Task {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            closeTask = nil
            pendingFallback = nil
            if let closeFormSheet {
                closeFormSheet()
            } else {
                fallback()
            }
        }
    }
}

struct ToastStateModifier: ViewModifier {
    @Bindable var state: ToastState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.closeFormSheet) private var closeFormSheet

    func body(content: Content) -> some View {
        content
            .disabled(state.isClosing)
            .onAppear {
                state.closeFormSheet = closeFormSheet
                state.resumePendingClose()
            }
            .onDisappear { state.cancelPendingClose() }
            .overlay(alignment: .top) {
                if state.isPresented {
                    ToastView(message: state.message, isError: state.isError)
                        .padding(.top, 8)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .zIndex(1)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: state.isPresented)
            .task(id: state.presentationID) {
                guard state.isPresented, !Task.isCancelled else { return }
                AccessibilityNotification.Announcement(state.message).post()
                await state.autoHide()
            }
    }
}

/// Shows a toast for a message owned by a service (such as `DataOperationCoordinator.notice`)
/// instead of a `ToastState`. Each `id` is announced to VoiceOver once and cleared through
/// `onExpire` after the same duration as `ToastState`, so errors stay up for 4 seconds.
struct ToastNoticeModifier: ViewModifier {
    let message: String?
    let isError: Bool
    let id: UUID?
    let onExpire: (UUID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let message {
                    ToastView(message: message, isError: isError)
                        .padding(.top, 8)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .zIndex(1)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: id)
            .task(id: id) {
                guard let id, let message else { return }
                AccessibilityNotification.Announcement(message).post()
                do { try await Task.sleep(for: ToastState.autoHideDuration(isError: isError)) } catch { return }
                onExpire(id)
            }
    }
}

extension View {
    func toastNotice(message: String?, isError: Bool, id: UUID?, onExpire: @escaping (UUID) -> Void) -> some View {
        modifier(ToastNoticeModifier(message: message, isError: isError, id: id, onExpire: onExpire))
    }
}

extension ModelContext {
    /// A form applies its draft synchronously between prepare and save. Flush
    /// earlier edits first so a failed save can roll back just this attempt.
    @MainActor
    func prepareForEdit(reportingTo toast: ToastState) -> Bool {
        guard !toast.isClosing else { return false }
        guard !hasChanges || saveWithLogging() else {
            toast.show(appLocalized("Could not save changes. Please try again.", comment: "Save failure"), isError: true)
            return false
        }
        return true
    }

    @MainActor
    func saveEdit(reportingTo toast: ToastState) -> Bool {
        guard saveWithLogging() else {
            rollback()
            toast.show(appLocalized("Could not save changes. Please try again.", comment: "Save failure"), isError: true)
            return false
        }
        return true
    }
}
