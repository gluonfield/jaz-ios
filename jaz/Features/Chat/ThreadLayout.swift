import SwiftUI

/// A thread's frame: the transcript above the composer dock. New Chat draws a
/// just-sent first message in the same frame, so the thread replaces it in
/// place.
struct ThreadScaffold<Transcript: View, Dock: View>: View {
    @ViewBuilder var transcript: Transcript
    @ViewBuilder var dock: Dock

    var body: some View {
        VStack(spacing: 0) {
            transcript
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            dock
                .padding(.bottom, 6)
        }
    }
}

extension View {
    /// The reading column a transcript's turns sit in.
    func transcriptColumn() -> some View {
        padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}

extension AnyTransition {
    /// A sent message rising out of the composer.
    static func sentMessage(reduceMotion: Bool) -> AnyTransition {
        let appearance: AnyTransition = reduceMotion
            ? .opacity
            : .opacity.combined(with: .scale(scale: 0.94, anchor: .bottomTrailing))
        return appearance.animation(.spring(response: 0.32, dampingFraction: 0.86))
    }

    /// The live status line settling in just after a sent message lands.
    static func statusLine(reduceMotion: Bool) -> AnyTransition {
        .opacity.animation(.easeOut(duration: 0.25).delay(reduceMotion ? 0 : 0.15))
    }
}

/// A thread's toolbar: start a new chat, and the thread's actions.
struct ThreadToolbar: ToolbarContent {
    var findOpen = false
    var onNewChat: () -> Void
    var onFind: () -> Void = {}
    var onShowContext: () -> Void = {}
    var onShowTokenUsage: () -> Void = {}

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: onNewChat) {
                Image(systemName: "plus")
            }
            .keyboardShortcut("n", modifiers: .command)
            .accessibilityLabel("Start new chat")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button(action: onFind) {
                    Label(findOpen ? "Close find" : "Find", systemImage: "magnifyingglass")
                }
                .keyboardShortcut("f", modifiers: .command)

                Button(action: onShowContext) {
                    Label("Thread Context", systemImage: "sidebar.right")
                }

                Button(action: onShowTokenUsage) {
                    Label("Token usage", systemImage: "chart.bar")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More thread actions")
        }
    }
}
