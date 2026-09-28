import SwiftUI

struct ModelPickerSheet: View {
    let agent: String
    @Binding var selectedModel: String
    @Binding var selectedReasoningEffort: String
    let defaultModel: String
    let models: [ModelCatalogEntry]
    let reasoningOptions: [ReasoningEffortOption]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""
    @ScaledMetric(relativeTo: .body) private var labelSize = 18

    private var filtered: [ModelCatalogEntry] {
        let q = query.trimmed.lowercased()
        guard !q.isEmpty else { return models }
        return models.filter {
            $0.label.lowercased().contains(q)
                || $0.value.lowercased().contains(q)
                || ($0.aliases?.contains { $0.lowercased().contains(q) } ?? false)
                || ($0.description?.lowercased().contains(q) ?? false)
        }
    }

    private var reasoningLabel: String {
        if let option = reasoningOptions.first(where: { $0.value == selectedReasoningEffort }) {
            return option.label
        }
        if selectedReasoningEffort.isEmpty {
            return reasoningOptions.count == 1 ? reasoningOptions[0].label : "Default"
        }
        return selectedReasoningEffort
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                searchField
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                if !reasoningOptions.isEmpty {
                    reasoningMenu
                        .padding(.horizontal, 24)
                }
                ScrollView {
                    LazyVStack(spacing: 4) {
                        if filtered.isEmpty {
                            emptyState
                        } else {
                            ForEach(filtered) { suggestion in
                                Button {
                                    selectedModel = isConfiguredDefault(suggestion) ? "" : suggestion.value
                                    dismiss()
                                } label: {
                                    modelRow(suggestion)
                                }
                                .buttonStyle(PickerRowButtonStyle(selected: isModelSelected(suggestion)))
                                .accessibilityAddTraits(isModelSelected(suggestion) ? .isSelected : [])
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text("Model")
                            .font(.headline)
                            .foregroundStyle(JazTheme.ink)
                        if !agent.isEmpty {
                            Text(AgentCatalog.visual(for: agent).displayName)
                                .font(.caption)
                                .foregroundStyle(JazTheme.ink2)
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") {
                        dismiss()
                    }
                    .labelStyle(.iconOnly)
                }
            }
        }
        .tint(JazTheme.ink)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18))
                .foregroundStyle(JazTheme.ink2)
                .accessibilityHidden(true)
            TextField("Search models", text: $query, prompt: Text("Search models").foregroundStyle(JazTheme.ink3))
                .font(.system(size: labelSize))
                .foregroundStyle(JazTheme.ink)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(JazTheme.ink2)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, query.isEmpty ? 18 : 4)
        .padding(.vertical, 4)
        .frame(minHeight: 54)
        .background(JazTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var reasoningMenu: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text("Reasoning")
                .font(.subheadline)
                .foregroundStyle(JazTheme.ink2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Picker("Reasoning effort", selection: $selectedReasoningEffort) {
                    ForEach(reasoningOptions, id: \.value) { option in
                        Text(option.label).tag(option.value)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(reasoningLabel)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(JazTheme.ink)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Reasoning effort")
            .accessibilityValue(reasoningLabel)
        }
    }

    private func isModelSelected(_ model: ModelCatalogEntry) -> Bool {
        selectedModel == model.value || (selectedModel.isEmpty && isConfiguredDefault(model))
    }

    private func isConfiguredDefault(_ model: ModelCatalogEntry) -> Bool {
        NewChatModelCatalog.model(for: defaultModel, models: models)?.id == model.id
    }

    private func modelRow(_ suggestion: ModelCatalogEntry) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(suggestion.label)
                    .font(.system(size: labelSize, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                if let description = suggestion.description, !description.isEmpty {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(2)
                }
                if models.contains(where: { $0.id != suggestion.id && $0.label == suggestion.label }) {
                    Text(suggestion.value)
                        .font(.caption.monospaced())
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            PickerSelectionMark(selected: isModelSelected(suggestion))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text(query.isEmpty ? "No models available" : "No matches")
                .font(.headline)
                .foregroundStyle(JazTheme.ink)
            if !query.isEmpty {
                Text("Try another name or model ID.")
                    .font(.subheadline)
                    .foregroundStyle(JazTheme.ink2)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}
