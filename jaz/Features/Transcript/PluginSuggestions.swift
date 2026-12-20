import SwiftUI

struct PluginSuggestions: View {
    let ids: [String]
    @Environment(PluginStore.self) private var store
    @State private var showing = false
    @State private var path: [String] = []

    static func ids(in paragraph: String) -> [String] {
        guard paragraph.contains("jaz://"), paragraph.utf8.count <= TranscriptTextBudget.inlineBytes else { return [] }
        var ids: [String] = []
        for line in paragraph.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            let link = text.wholeMatch(of: /\[[^\]]*\]\(([^)]+)\)/)?.1 ?? text[...]
            guard let match = link.wholeMatch(of: #/jaz://(?:connect/([\w.-]+)|plugin/([\w.-]+)(?:/connect)?)/#),
                  let id = match.1 ?? match.2 else { return [] }
            if !ids.contains(String(id)) { ids.append(String(id)) }
        }
        return ids
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Suggested plugins")
                .font(.subheadline.weight(.medium))
                .padding(12)
            Divider()
            ForEach(ids, id: \.self) { id in
                if store.loadError != nil {
                    Button("Retry loading \(id)") { Task { await store.refresh() } }.padding(12)
                } else if let plugin = store.plugin(id) {
                    HStack {
                        Button {
                            path = [id]
                            showing = true
                        } label: {
                            PluginLabel(plugin: plugin)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        PluginNextStep(plugin: plugin)
                            .buttonStyle(.bordered)
                            .labelStyle(.titleOnly)
                            .controlSize(.small)
                            .fixedSize()
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                } else if store.loading {
                    ProgressView().padding()
                } else {
                    Text("\(id) is unavailable").padding(12)
                }
            }
            Button {
                path = []
                showing = true
            } label: {
                HStack(spacing: 6) {
                    HStack(spacing: -5) {
                        ForEach(store.catalog.filter { $0.origin == "builtin" && !ids.contains($0.id) }.prefix(4)) { plugin in
                            PluginIcon(plugin: plugin, side: 16)
                                .padding(3)
                                .background(JazTheme.surface, in: .rect(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(JazTheme.borderDim))
                        }
                    }
                    Text("Browse more plugins")
                    Image(systemName: "arrow.up.right").font(.caption)
                }
                .font(.subheadline)
                .foregroundStyle(JazTheme.ink2)
                .frame(minHeight: 44)
                .padding(.horizontal, 12)
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(JazTheme.ink)
        .background(JazTheme.bg, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(JazTheme.borderDim))
        .sheet(isPresented: $showing) {
            PluginMarketplace(path: $path)
        }
    }
}
