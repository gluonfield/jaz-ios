import SwiftUI

enum InputSurface {
    static let compactRowHeight: CGFloat = 44
}

extension View {
    /// Shared chrome for message and search inputs: glass, so what scrolls
    /// behind an input shows through it.
    func jazInputSurface(compact: Bool = false) -> some View {
        padding(.horizontal, compact ? 5 : 8)
            .padding(.vertical, compact ? 3 : 8)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: compact ? 25 : 28, style: .continuous))
    }
}
