import SwiftUI

struct BotArtifactsView: View {
    let botID: String
    let items: [BotArtifact]

    @Environment(StreamCoordinator.self) private var streams
    @Environment(ConnectionStore.self) private var connection
    @State private var destination: ThreadContentDestination?

    var body: some View {
        if items.isEmpty {
            BotPanelNote(text: "No artifacts yet.")
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 144), spacing: 12)], spacing: 18) {
                ForEach(items) { item in
                    Button {
                        destination = item.widget.map(ThreadContentDestination.widget) ?? .app(item.id)
                    } label: {
                        tile(item)
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(item.title)
                    .accessibilityValue(item.widget == nil ? "App" : "Widget")
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .sheet(item: $destination) { target in
                ThreadContentSheet(sessionID: botID, destination: target, onSendPrompt: { text, attachments in
                    guard connection.canWriteWorkspace else { return }
                    streams.sendMessage(sessionID: botID, text: text, planRequested: false, attachments: attachments)
                })
            }
        }
    }

    private func tile(_ item: BotArtifact) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Group {
                if let widget = item.widget {
                    AppThumbnail(kind: .artifact, content: .html(widget.widgetCode))
                } else {
                    AppPreview(kind: .artifact, source: .init(id: item.id, contentKey: .updatedAt(item.updatedAt)))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
            .padding(.bottom, 4)
            Text(item.title)
                .font(JazFont.ui(14, weight: .medium))
                .foregroundStyle(JazTheme.ink)
                .lineLimit(1)
            Text(item.widget == nil ? "App" : "Widget")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
        }
        .contentShape(Rectangle())
    }
}
