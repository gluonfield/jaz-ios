import AppIntents
import SwiftUI
import WidgetKit

struct JazArtifactWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: ArtifactCatalog.kind, intent: ChooseArtifact.self, provider: ArtifactTimeline()) { entry in
            Group {
                if let snapshot = entry.snapshot {
                    ArtifactWidgetView(snapshot: snapshot, sourceID: entry.sourceID, family: entry.family, link: entry.link, offline: entry.offline)
                } else {
                    Label(entry.link == nil ? "Choose an artifact in Edit Widget" : "Open Jaz to refresh", systemImage: "square.grid.2x2")
                        .font(.subheadline)
                }
            }
            .widgetURL(entry.link)
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Artifact")
        .description("See updates and take actions from a saved Jaz artifact.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .pushHandler(ArtifactPush.self)
    }
}

private struct ArtifactPush: WidgetPushHandler {
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        let token = widgets.contains { $0.kind == ArtifactCatalog.kind } ? pushInfo.token : nil
        UserDefaults(suiteName: SystemActionStore.suite)?.set(token, forKey: ArtifactCatalog.kind)
    }
}

private struct ArtifactTimeline: AppIntentTimelineProvider {
    struct Entry: TimelineEntry {
        var date = Date()
        let family: WidgetFamily
        var sourceID = ""
        var link: URL?
        var snapshot: ArtifactSnapshot?
        var offline = false
    }

    func placeholder(in context: Context) -> Entry {
        Entry(family: context.family, snapshot: ArtifactSnapshot(
            id: "preview", title: "Reading", bundle: "", revision: 0,
            widget: .init(format: "jaz-widget/2", small: .init(type: .vstack, children: [
                .init(type: .text, text: "Reading", style: .headline),
                .init(type: .metric, value: 30, unit: "/ 45 min"),
                .init(type: .progress, value: 30, goal: 45)
            ]))
        ))
    }

    func snapshot(for configuration: ChooseArtifact, in context: Context) async -> Entry {
        guard !context.isPreview, let source = ArtifactCatalog.sources.first(where: { $0.id == configuration.artifact?.id }),
              source.expires > Date() else { return placeholder(in: context) }
        return Entry(family: context.family, sourceID: source.id, link: source.link, snapshot: source.snapshot)
    }

    func timeline(for configuration: ChooseArtifact, in context: Context) async -> Timeline<Entry> {
        var entry = Entry(family: context.family)
        let retry = Date().addingTimeInterval(1800)
        guard let source = ArtifactCatalog.sources.first(where: { $0.id == configuration.artifact?.id }) else {
            return Timeline(entries: [entry], policy: .after(retry))
        }
        entry.link = source.link
        entry.sourceID = source.id
        var expired = entry
        guard source.expires > Date() else { return Timeline(entries: [expired], policy: .never) }
        do {
            entry.snapshot = try await source.fetch()
        } catch let error as URLError where [.notConnectedToInternet, .timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost].contains(error.code) {
            entry.snapshot = source.snapshot
            entry.offline = true
        } catch {
            return Timeline(entries: [expired], policy: .after(retry))
        }
        expired.date = source.expires
        return Timeline(entries: [entry, expired], policy: .after(retry))
    }
}
