import CoreText
import SwiftUI
import UIKit

/// The same square grain, cobalt palette and ridgelines as desktop's DitherArt.
/// Static canvases keep the connection screen quiet and do no idle animation work.
struct ConnectionWordmark: View {
    var body: some View {
        Canvas { context, size in
            let pitch = size.width / 112
            for dot in Self.dots {
                let rect = CGRect(
                    x: CGFloat(dot.x) * pitch,
                    y: CGFloat(dot.y) * pitch,
                    width: pitch * 0.75,
                    height: pitch * 0.75
                )
                context.fill(Path(rect), with: .color(ConnectionGrain.color(dot.seed)))
            }
        }
        .aspectRatio(112.0 / 48.0, contentMode: .fit)
        .accessibilityLabel("Jaz")
        .accessibilityAddTraits(.isImage)
        .allowsHitTesting(false)
    }

    private struct Dot {
        let x: Int
        let y: Int
        let seed: UInt32
    }

    private static let dots: [Dot] = {
        let cols = 112
        let rows = 48
        var pixels = [UInt8](repeating: 0, count: cols * rows)
        pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: cols,
                height: rows,
                bitsPerComponent: 8,
                bytesPerRow: cols,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return
            }
            let text = NSAttributedString(string: "jaz", attributes: [
                .font: UIFont.systemFont(ofSize: 100, weight: .semibold),
                .foregroundColor: UIColor.white,
                .kern: -3,
            ])
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let scale = min(CGFloat(cols) * 0.9 / bounds.width, CGFloat(rows) * 0.88 / bounds.height)
            context.translateBy(
                x: (CGFloat(cols) - bounds.width * scale) / 2,
                y: (CGFloat(rows) - bounds.height * scale) / 2
            )
            context.scaleBy(x: scale, y: scale)
            context.textPosition = CGPoint(x: -bounds.minX, y: -bounds.minY)
            CTLineDraw(line, context)
        }
        var dots: [Dot] = []
        for y in 0..<rows {
            for x in 0..<cols {
                let coverage = Double(pixels[y * cols + x]) / 255
                let seed = ConnectionGrain.hash(x + y * cols)
                if coverage > 0.05 && coverage > ConnectionGrain.threshold(x: x, y: y, seed: seed) {
                    dots.append(Dot(x: x, y: y, seed: seed))
                }
            }
        }
        return dots
    }()
}

struct ConnectionLandscape: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let pitch: CGFloat = 4
            let cols = Int(ceil(size.width / pitch))
            let rows = Int(ceil(size.height / pitch))
            let terrainRows = 44.0
            for x in 0..<cols {
                let back = ridge(x: x, rows: terrainRows, seed: 77, lift: 0.95)
                let front = ridge(x: x, rows: terrainRows, seed: 86, lift: 0.55)
                for y in 0..<rows {
                    let seed = ConnectionGrain.hash(x + y * cols)
                    let terrainY = Double(y) - Double(rows) + terrainRows
                    let coverage = terrainY >= front ? 0.9 : terrainY >= back ? 0.3 : sky(x: x, y: y, cols: cols)
                    guard coverage > ConnectionGrain.threshold(x: x, y: y, seed: seed) else {
                        continue
                    }
                    let rect = CGRect(x: CGFloat(x) * pitch, y: CGFloat(y) * pitch, width: 3, height: 3)
                    context.fill(Path(rect), with: .color(ConnectionGrain.color(seed)))
                }
            }
        }
        .frame(height: 260)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func ridge(x: Int, rows: Double, seed: Int, lift: Double) -> Double {
        let u = Double(x) / (rows * 4)
        let s1 = Double(ConnectionGrain.hash(seed) % 628) / 100
        let s2 = Double(ConnectionGrain.hash(seed + 1) % 628) / 100
        let s3 = Double(ConnectionGrain.hash(seed + 2) % 628) / 100
        let value = 0.55 * (1 - abs(sin(u * 2.1 + s1)))
            + 0.3 * (1 - abs(sin(u * 5.3 + s2)))
            + 0.15 * (1 - abs(sin(u * 12.7 + s3)))
        return rows * (1 - lift * (0.2 + 0.8 * value))
    }

    private func sky(x: Int, y: Int, cols: Int) -> Double {
        let dx = Double(x) - Double(cols) * 0.8
        let dy = Double(y) - 16
        let distance = hypot(dx, dy)
        if colorScheme == .dark {
            if distance < 8 && hypot(dx - 4, dy + 2) >= 7 {
                return 0.9
            }
            let star = ConnectionGrain.hash(x * 131 + y * 197)
            return y < 27 && distance > 12 && star % 311 == 0 ? 0.7 : 0
        }
        if distance < 7 {
            return 0.8
        }
        let angle = atan2(dy, dx)
        return distance > 10 && distance < 13 && abs(sin(angle * 4)) < 0.22 ? 0.7 : 0
    }
}

private enum ConnectionGrain {
    static func hash(_ value: Int) -> UInt32 {
        var x = UInt32(truncatingIfNeeded: value) &+ 0x9e3779b9
        x = (x ^ (x >> 16)) &* 0x21f0aaad
        x = (x ^ (x >> 15)) &* 0x735a2d97
        return x ^ (x >> 15)
    }

    static func threshold(x: Int, y: Int, seed: UInt32) -> Double {
        let ordered = (Double(bayer[(y % 8) * 8 + x % 8]) + 0.5) / 64
        let noise = Double(seed % 4096) / 4096
        return 0.92 * (0.7 * ordered + 0.3 * noise)
    }

    static func color(_ seed: UInt32) -> Color {
        switch seed % 1000 {
        case 0..<30:
            return JazTheme.rainbow[Int(seed % 5)]
        case 30..<130:
            return JazTheme.ink.opacity(0.8)
        case 130..<340:
            return JazTheme.primaryStrong
        default:
            return JazTheme.primary
        }
    }

    private static let bayer = [
        0, 32, 8, 40, 2, 34, 10, 42,
        48, 16, 56, 24, 50, 18, 58, 26,
        12, 44, 4, 36, 14, 46, 6, 38,
        60, 28, 52, 20, 62, 30, 54, 22,
        3, 35, 11, 43, 1, 33, 9, 41,
        51, 19, 59, 27, 49, 17, 57, 25,
        15, 47, 7, 39, 13, 45, 5, 37,
        63, 31, 55, 23, 61, 29, 53, 21,
    ]
}

struct ConnectionButtonStyle: ButtonStyle {
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(primary ? JazTheme.onPrimary : JazTheme.ink)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(primary ? JazTheme.primary : JazTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
