import SwiftUI

extension View {
    func toast(_ state: ToastState) -> some View {
        modifier(ToastStateModifier(state: state))
    }
}
