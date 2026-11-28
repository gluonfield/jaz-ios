import SwiftUI

struct AgentPickerSheet: View {
    let agents: [String]
    @Binding var selection: String
    var settings: AgentSettings? = nil
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var labelSize = 18

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 4) {
                    if agents.isEmpty {
                        emptyState
                    } else {
                        ForEach(agents, id: \.self) { agent in
                            Button {
                                selection = agent
                                dismiss()
                            } label: {
                                HStack(spacing: 16) {
                                    AgentLogoView(
                                        agent: settings?.agentLogoKey(for: agent) ?? agent,
                                        size: 28
                                    )
                                        .frame(width: 32, height: 32)
                                        .accessibilityHidden(true)
                                    Text(settings?.agentDisplayName(for: agent) ?? AgentCatalog.visual(for: agent).displayName)
                                        .font(.system(size: labelSize, weight: .medium))
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 8)
                                    PickerSelectionMark(selected: agent == selection)
                                }
                                .foregroundStyle(JazTheme.ink)
                            }
                            .buttonStyle(PickerRowButtonStyle(selected: agent == selection))
                            .accessibilityAddTraits(agent == selection ? .isSelected : [])
                        }
                    }
                }
                .padding(16)
            }
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Coding agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") {
                        dismiss()
                    }
                    .labelStyle(.iconOnly)
                }
            }
        }
        .tint(JazTheme.ink)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text("No agents available")
                .font(.headline)
                .foregroundStyle(JazTheme.ink)
            Text("Connect an agent in Jaz settings.")
                .font(.subheadline)
                .foregroundStyle(JazTheme.ink2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}
