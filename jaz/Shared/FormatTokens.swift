import Foundation

func formatTokens(_ value: Int) -> String {
    if value < 1_000 { return String(value) }
    if value < 1_000_000 { return trimZero(String(format: "%.1f", Double(value) / 1_000)) + "k" }
    return trimZero(String(format: "%.1f", Double(value) / 1_000_000)) + "M"
}

private func trimZero(_ value: String) -> String {
    value.hasSuffix(".0") ? String(value.dropLast(2)) : value
}

