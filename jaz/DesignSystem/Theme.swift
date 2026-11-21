import SwiftUI
import UIKit

enum JazTheme {
    // Color tokens mirror jaz/frontend/.../styles/globals.css verbatim.
    // Per-mode chroma differs, so all tokens use the `pair(lL:cL:hL:lD:cD:hD:)`
    // form to faithfully preserve the frontend's OKLCh values.

    static let bg = pair(lL: 0.963, cL: 0.007, hL: 262, lD: 0.208, cD: 0.007, hD: 262)
    static let surface = pair(lL: 0.94, cL: 0.009, hL: 262, lD: 0.248, cD: 0.008, hD: 262)
    static let surface2 = pair(lL: 0.906, cL: 0.011, hL: 262, lD: 0.298, cD: 0.009, hD: 262)
    // Frontend has no `surface-3`; we extrapolate one step further for cases
    // where iOS needs an additional luminance step (e.g. disabled fills).
    static let surface3 = pair(lL: 0.875, cL: 0.011, hL: 262, lD: 0.348, cD: 0.010, hD: 262)

    static let ink = pair(lL: 0.27, cL: 0.01, hL: 262, lD: 0.945, cD: 0.004, hD: 262)
    static let ink2 = pair(lL: 0.5, cL: 0.01, hL: 262, lD: 0.76, cD: 0.006, hD: 262)
    static let ink3 = pair(lL: 0.57, cL: 0.01, hL: 262, lD: 0.62, cD: 0.007, hD: 262)

    // The interface is monochrome: primary actions, selection, focus and
    // icons use ink with background-coloured glyphs, like the New Chat button.
    static let primary = ink
    static let primaryStrong = ink
    static let primarySoft = surface2
    static let onPrimary = bg
    // The frontend's `bubble-sent` with this theme's primary: `primary-soft`
    // in light, 40% primary over `surface` in dark.
    static let bubbleSent = pair(lL: 0.906, cL: 0.011, hL: 262, lD: 0.527, cD: 0.006, hD: 262)

    static let accent = pair(lL: 0.62, cL: 0.13, hL: 55, lD: 0.72, cD: 0.12, hD: 55)
    static let accentStrong = pair(lL: 0.52, cL: 0.12, hL: 55, lD: 0.78, cD: 0.12, hD: 55)
    static let accentSoft = pair(lL: 0.94, cL: 0.035, hL: 55, lD: 0.33, cD: 0.05, hD: 55)

    static let running = pair(lL: 0.52, cL: 0.12, hL: 75, lD: 0.74, cD: 0.13, hD: 75)
    static let ok = pair(lL: 0.45, cL: 0.14, hL: 145, lD: 0.72, cD: 0.14, hD: 145)
    static let danger = pair(lL: 0.55, cL: 0.19, hL: 25, lD: 0.68, cD: 0.18, hD: 25)
    static let dangerSoft = pair(lL: 0.95, cL: 0.025, hL: 25, lD: 0.32, cD: 0.07, hD: 25)
    static let warning = pair(lL: 0.60, cL: 0.13, hL: 75, lD: 0.76, cD: 0.13, hD: 75)

    static let border = pair(lL: 0.853, cL: 0.01, hL: 262, lD: 0.325, cD: 0.009, hD: 262)
    static let borderDim = pair(lL: 0.89, cL: 0.008, hL: 262, lD: 0.285, cD: 0.008, hD: 262)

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
    /// Global type scale. Bumped slightly above 1.0 so text reads a touch larger
    /// everywhere without retouching individual call sites.
    static let scale: CGFloat = 1.08

    static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size * scale, weight: weight, design: .default)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size * scale, weight: weight, design: .monospaced)
    }

    /// The UIKit font `ui(_:weight:)` draws, for text UIKit lays out.
    static func uiFont(_ size: CGFloat, weight: Font.Weight = .regular) -> UIFont {
        .systemFont(ofSize: size * scale, weight: uiWeight(weight))
    }

    /// The UIKit font `mono(_:weight:)` draws.
    static func uiMono(_ size: CGFloat, weight: Font.Weight = .regular) -> UIFont {
        .monospacedSystemFont(ofSize: size * scale, weight: uiWeight(weight))
    }

    private static func uiWeight(_ weight: Font.Weight) -> UIFont.Weight {
        switch weight {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
    }
}

extension Font {
    /// System font pre-scaled by the global Jaz type scale, so raw `.system(size:)`
    /// call sites (icons and text that don't go through `JazFont`) grow together
    /// with the rest of the app. Mirrors `Font.system(size:weight:design:)`.
    static func jazSystem(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * JazFont.scale, weight: weight, design: design)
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
    var pressedScale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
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

    /// Fades scrolling content to transparent at the edges as it dissolves under
    /// the nav/header (top) and into the bottom safe area (bottom) — a pure alpha
    /// fade (content stays slightly readable), never a blur. Also suppresses iOS
    /// 26's automatic scroll-edge blur. `top`/`bottom` are fade distances in points,
    /// sized to each screen's chrome. Keep `bottom` SMALL where content rests at the
    /// bottom (e.g. a transcript above a composer): it must cover the safe-area /
    /// bar region only, not reach up into the latest message you're reading.
    func jazScrollEdgeFade(top: CGFloat = 72, bottom: CGFloat = 0) -> some View {
        scrollEdgeEffectHidden(true, for: .all)
            .mask(alignment: .top) {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: top)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: bottom)
                }
                .ignoresSafeArea()
            }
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
