import Accessibility
import SwiftUI

struct ConfirmationDialog: View {
    @Binding var isPresented: Bool
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    var confirmTitle: LocalizedStringKey = "Confirm"
    var confirmRole: ButtonRole? = nil
    let onConfirm: () -> Void

    var body: some View {
        ModalDialog(
            isPresented: $isPresented,
            title: title,
            message: message,
            actions: [.cancel, .init(title: confirmTitle, role: confirmRole, action: onConfirm)],
            cancelIndex: 0,
            allowsHorizontalActions: true
        )
    }
}

/// Offers several actions, with the recommended one first and prominent.
struct ChoiceDialog: View {
    struct Choice {
        let title: LocalizedStringKey
        var role: ButtonRole? = nil
        /// The recommended choice: drawn prominent and bound to Return.
        var isDefault = false
        let action: () -> Void

        fileprivate static let cancel = Self(title: "Cancel", role: .cancel, action: {})
    }

    @Binding var isPresented: Bool
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let choices: [Choice]

    var body: some View {
        ModalDialog(
            isPresented: $isPresented,
            title: title,
            message: message,
            actions: choices + [.cancel],
            cancelIndex: choices.count
        )
    }
}

private struct ModalDialog: View {
    @Binding var isPresented: Bool
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let actions: [ChoiceDialog.Choice]
    let cancelIndex: Int
    var allowsHorizontalActions = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ZStack {
            if isPresented {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .onTapGesture { isPresented = false }
                    .accessibilityHidden(true)

                panel
                    .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isPresented)
    }

    private var panel: some View {
        DialogPanel(
            title: title,
            message: message,
            actions: actions,
            cancelIndex: cancelIndex,
            horizontalActions: allowsHorizontalActions && !dynamicTypeSize.isAccessibilitySize
        ) { action in
            // The action may need the pending record, or advance a reset step.
            action()
            isPresented = false
        }
        .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 16 : 40)
        .padding(.vertical, 12)
    }
}

/// Mounted only while its dialog is visible, so each presentation gets fresh focus.
private struct DialogPanel: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let actions: [ChoiceDialog.Choice]
    let cancelIndex: Int
    let horizontalActions: Bool
    let perform: (() -> Void) -> Void

    @State private var contentHeight: CGFloat?
    @FocusState private var focusedAction: Int?
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)

                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                let layout = horizontalActions ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 10))
                layout {
                    ForEach(actions.indices, id: \.self) { index in
                        actionButton(at: index)
                            .focused($focusedAction, equals: index)
                    }
                }
            }
            .padding(24)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        // Fit short dialogs and give taller ones a viewport within the screen.
        .frame(maxWidth: 440, maxHeight: contentHeight)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .defaultFocus($focusedAction, cancelIndex)
        .accessibilityAction(.escape) { perform(actions[cancelIndex].action) }
        .onKeyPress(keys: [.tab]) { key in
            let direction = key.modifiers.contains(.shift) ? -1 : 1
            if let focusedAction {
                self.focusedAction = (focusedAction + direction + actions.count) % actions.count
            } else {
                focusedAction = cancelIndex
            }
            return .handled
        }
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            AccessibilityNotification.ScreenChanged().post()
            titleFocused = true
            focusedAction = cancelIndex
        }
    }

    @ViewBuilder
    private func actionButton(at index: Int) -> some View {
        let action = actions[index]
        let button = Button(role: action.role) {
            perform(action.action)
        } label: {
            Text(action.title)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
        }
        if index == cancelIndex {
            button
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
        } else if action.isDefault {
            button
                .tint(action.role == .destructive ? .red : .barnGreenFill)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        } else {
            button
                .tint(action.role == .destructive ? .red : nil)
                .buttonStyle(.bordered)
        }
    }
}

/// True while any `modalOverlay` in the subtree is presented, so a host can
/// block controls outside it (see `FormSheet`).
struct ModalOverlayPresentedKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct ModalOverlay<Overlay: View>: ViewModifier {
    #if os(macOS)
    @Environment(\.resetFocus) private var resetFocus
    @Namespace private var backgroundFocus
    #endif

    let isPresented: Bool
    @ViewBuilder let overlay: () -> Overlay

    func body(content: Content) -> some View {
        content
            .modalBackground(isBlocked: isPresented)
            #if os(macOS)
            .focusScope(backgroundFocus)
            #endif
            .overlay(content: overlay)
            // Transform, not set: an outer overlay must not hide an inner one.
            .transformPreference(ModalOverlayPresentedKey.self) { $0 = $0 || isPresented }
            .onChange(of: isPresented) { _, presented in
                if !presented {
                    #if os(macOS)
                    resetFocus(in: backgroundFocus)
                    #endif
                    AccessibilityNotification.ScreenChanged().post()
                }
            }
    }
}

extension View {
    /// Use on content behind a modal, including actions hosted in a toolbar.
    func modalBackground(isBlocked: Bool) -> some View {
        disabled(isBlocked)
            .accessibilityHidden(isBlocked)
    }

    func modalOverlay(isPresented: Bool, @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(ModalOverlay(isPresented: isPresented, overlay: content))
    }

    /// Covers an edit form when its record was removed on this or another device.
    func deletedRecordNotice(_ isDeleted: Bool) -> some View {
        modalOverlay(isPresented: isDeleted) {
            if isDeleted {
                DeletedRecordNotice()
            }
        }
    }
}

private struct DeletedRecordNotice: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closeFormSheet) private var closeFormSheet
    @FocusState private var doneFocused: Bool
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        ContentUnavailableView {
            Label("This item was deleted", systemImage: "trash.slash")
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
        } description: {
            Text("It was deleted on this or another device, so your changes can't be saved.")
        } actions: {
            Button("Done", role: .cancel) { close() }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
                .focused($doneFocused)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .defaultFocus($doneFocused, true)
        .accessibilityAction(.escape) { close() }
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            AccessibilityNotification.ScreenChanged().post()
            titleFocused = true
            doneFocused = true
            AccessibilityNotification.Announcement(
                appLocalized("This item was deleted", comment: "Announces that the record being edited was deleted")
            ).post()
        }
    }

    /// A form's DismissAction doesn't reliably close a sheet on macOS.
    private func close() {
        if let closeFormSheet {
            closeFormSheet()
        } else {
            dismiss()
        }
    }
}

#Preview {
    ConfirmationDialog(
        isPresented: .constant(true),
        title: "Delete Horse",
        message: "Are you sure you want to delete this horse? This action cannot be undone.",
        confirmTitle: "Delete",
        confirmRole: .destructive,
        onConfirm: {}
    )
}
