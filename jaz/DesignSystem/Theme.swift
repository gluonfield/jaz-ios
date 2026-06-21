import SwiftUI
import UIKit

enum JazTheme {
    static let bg = pair(l: 0.963, d: 0.105, c: 0.003, h: 262)
    static let surface = pair(l: 0.94, d: 0.175, c: 0.004, h: 262)
    static let surface2 = pair(l: 0.906, d: 0.225, c: 0.005, h: 262)
    static let surface3 = pair(l: 0.875, d: 0.27, c: 0.006, h: 262)

    static let ink = pair(l: 0.27, d: 0.96, c: 0.005, h: 262)
    static let ink2 = pair(l: 0.50, d: 0.74, c: 0.005, h: 262)
    static let ink3 = pair(l: 0.57, d: 0.55, c: 0.005, h: 262)

    static let primary = pair(l: 0.50, d: 0.79, c: 0.13, h: 262)
    static let primaryStrong = pair(l: 0.43, d: 0.85, c: 0.13, h: 262)
    static let primarySoft = pair(
        lL: 0.92, cL: 0.035, hL: 262,
        lD: 0.30, cD: 0.05, hD: 262
    )
    static let onPrimary = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.oklch(l: 0.10, c: 0.003, h: 262)
            : UIColor.white
    })

    static let accent = pair(l: 0.62, d: 0.72, c: 0.13, h: 55)
    static let accentSoft = pair(
        lL: 0.94, cL: 0.035, hL: 55,
        lD: 0.28, cD: 0.05, hD: 55
    )

    static let running = pair(l: 0.52, d: 0.74, c: 0.12, h: 75)
    static let ok = pair(l: 0.45, d: 0.72, c: 0.14, h: 145)
    static let danger = pair(l: 0.55, d: 0.68, c: 0.19, h: 25)
    static let dangerSoft = pair(
        lL: 0.95, cL: 0.025, hL: 25,
        lD: 0.28, cD: 0.07, hD: 25
    )
    static let warning = pair(l: 0.60, d: 0.76, c: 0.13, h: 75)

    static let border = pair(l: 0.853, d: 0.22, c: 0.004, h: 262)
    static let borderDim = pair(l: 0.89, d: 0.165, c: 0.003, h: 262)

    static let rainbow: [Color] = [
        pair(l: 0.62, d: 0.68, c: 0.19, h: 25),
        pair(l: 0.72, d: 0.80, c: 0.14, h: 90),
        pair(l: 0.60, d: 0.70, c: 0.15, h: 145),
        pair(l: 0.58, d: 0.68, c: 0.15, h: 230),
        pair(l: 0.55, d: 0.66, c: 0.18, h: 300),
    ]

    static let radiusControl: CGFloat = 10
    static let radiusCard: CGFloat = 12
    static let radiusPanel: CGFloat = 16
    static let radiusPill: CGFloat = 999
}

enum JazFont {
    static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

enum JazSpacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

private func pair(l: Double, d: Double, c: Double, h: Double) -> Color {
    Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.oklch(l: d, c: c, h: h)
            : UIColor.oklch(l: l, c: c, h: h)
    })
}

private func pair(lL: Double, cL: Double, hL: Double, lD: Double, cD: Double, hD: Double) -> Color {
    Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.oklch(l: lD, c: cD, h: hD)
            : UIColor.oklch(l: lL, c: cL, h: hL)
    })
}

extension UIColor {
    static func oklch(l: Double, c: Double, h: Double) -> UIColor {
        let hRad = h * .pi / 180
        let a = c * cos(hRad)
        let b = c * sin(hRad)

        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b

        let lc = l_ * l_ * l_
        let mc = m_ * m_ * m_
        let sc = s_ * s_ * s_

        let r = 4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc
        let g = -1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc
        let bl = -0.0041960863 * lc - 0.7034186147 * mc + 1.7076147010 * sc

        return UIColor(
            red: gammaEncode(r),
            green: gammaEncode(g),
            blue: gammaEncode(bl),
            alpha: 1
        )
    }
}

private func gammaEncode(_ x: Double) -> CGFloat {
    let v = max(0, min(1, x))
    let encoded = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1.0 / 2.4) - 0.055
    return CGFloat(max(0, min(1, encoded)))
}

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    func jazPanelBackground(cornerRadius: CGFloat = JazTheme.radiusCard) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
    }

    func jazAttachmentDropTarget(_ isTargeted: Bool, cornerRadius: CGFloat = JazTheme.radiusPanel) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(isTargeted ? JazTheme.primarySoft.opacity(0.42) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    isTargeted ? JazTheme.primary.opacity(0.5) : Color.clear,
                    lineWidth: isTargeted ? 1 : 0
                )
                .allowsHitTesting(false)
        )
        .animation(.easeOut(duration: 0.16), value: isTargeted)
    }
}
