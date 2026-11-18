import SwiftUI

extension View {
    /// Shared chrome for message and search inputs: glass, so what scrolls
    /// behind an input shows through it.
    func jazInputSurface() -> some View {
        padding(8)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}
