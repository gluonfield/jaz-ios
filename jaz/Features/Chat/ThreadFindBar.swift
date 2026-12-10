import SwiftUI

struct ThreadFindBar: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    var results: ThreadFindResults
    var loadingHistory: Bool
    var move: (Int) -> Void
    var close: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "magnifyingglass")
                .font(.jazSystem(21))
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            TextField("Find in thread", text: $query)
                .font(.jazSystem(18))
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused(focused)
                .submitLabel(.search)
                .onSubmit { move(1) }
                .accessibilityLabel("Find in thread")
            Text(results.query.isEmpty ? "" : "\(results.activeIndex.map { $0 + 1 } ?? 0)/\(results.matches.count)")
                .font(.jazSystem(12, weight: .medium).monospacedDigit())
                .foregroundStyle(JazTheme.ink3)
                .frame(minWidth: 32, alignment: .trailing)
                .accessibilityIdentifier("thread-find-count")
            if loadingHistory {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Searching earlier messages")
            }
            control("Previous match", icon: "chevron.up") { move(-1) }
                .disabled(results.activeIndex == nil)
                .keyboardShortcut(.upArrow, modifiers: .command)
            control("Next match", icon: "chevron.down") { move(1) }
                .disabled(results.activeIndex == nil)
                .keyboardShortcut(.downArrow, modifiers: .command)
            control("Close thread search", icon: "xmark", action: close)
                .keyboardShortcut(.cancelAction)
        }
        .foregroundStyle(JazTheme.ink)
        .jazInputSurface()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .task { focused.wrappedValue = true }
    }

    private func control(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.jazSystem(15, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
