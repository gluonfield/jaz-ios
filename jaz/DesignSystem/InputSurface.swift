import SwiftUI

extension View {
    /// Shared chrome for message and search inputs.
    func jazInputSurface() -> some View {
        padding(8)
            .background(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(JazTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
            )
    }
}
