import SwiftUI

struct CircularChromeButton: View {
    var systemImage: String
    var size: CGFloat = 36
    var iconSize: CGFloat = 14
    var tint: Color = JazTheme.ink

    var body: some View {
        Image(systemName: systemImage)
            .font(.jazSystem(iconSize, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(Circle().fill(JazTheme.surface2))
            .overlay(Circle().strokeBorder(JazTheme.border, lineWidth: 0.5))
            .contentShape(Circle())
    }
}
