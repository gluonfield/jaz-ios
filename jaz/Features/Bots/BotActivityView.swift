import SwiftUI

/// What a bot runs now: side chats and routine runs under way.
struct BotNowSection: View {
    let items: [BotActivityItem]
    var onOpenThread: (String) -> Void

    var body: some View {
        let running = items.running
        if !running.isEmpty {
            Section("Now") {
                ForEach(running) { item in
                    BotActivityLink(item: item, onOpenThread: onOpenThread)
                }
            }
        }
    }
}

/// The latest few things a bot did, and the way to all of them.
struct BotRecentActivitySection: View {
    let items: [BotActivityItem]
    var threadGraph: BotTaskThreadGraph?
    var started: [String: [BotActivityItem]] = [:]
    var sessions: [JazSession] = []
    var onOpenThread: (String) -> Void

    private static let shownCount = 4

    var body: some View {
        let finished = items.finished
        if items.isEmpty {
            Section("Recent activity") {
                BotPanelNote(text: "Side chats, routine runs and messages show up here.")
            }
        } else if !finished.isEmpty {
            let graph = threadGraph ?? BotTaskThreadGraph(started: started, sessions: sessions)
            Section("Recent activity") {
                ForEach(finished.prefix(Self.shownCount)) { item in
                    BotActivityLink(
                        item: item,
                        dated: true,
                        threadGraph: graph,
                        onOpenThread: onOpenThread
                    )
                }
                if finished.count > Self.shownCount {
                    NavigationLink(value: BotPanelDestination.activity) {
                        Text("All activity")
                            .font(JazFont.ui(15))
                            .foregroundStyle(JazTheme.ink)
                    }
                    .listRowBackground(JazTheme.surface)
                }
            }
        }
    }
}

/// Everything a bot did, as the desktop's Activity tab: what runs now, then
/// each day's side chats, routine runs, messages with other bots and changes
/// to its files, newest first.
struct BotActivityPage: View {
    let panel: BotPanel
    var sessions: [JazSession] = []
    var onOpenThread: (String) -> Void

    var body: some View {
        // The panel links here once the activity has loaded.
        let items = panel.activity?.items ?? []
        let graph = BotTaskThreadGraph(started: panel.activity?.started ?? [:], sessions: sessions)
        List {
            BotTasksSection(
                tasks: panel.activity?.owed ?? [],
                threadGraph: graph
            )
            BotNowSection(items: items, onOpenThread: onOpenThread)
            ForEach(Self.days(items.finished), id: \.title) { day in
                Section(day.title) {
                    ForEach(day.items) { item in
                        BotActivityLink(
                            item: item,
                            threadGraph: graph,
                            onOpenThread: onOpenThread
                        )
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(JazTheme.bg)
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Finished items by day, newest day first: "Today", then dates.
    private static func days(_ items: [BotActivityItem]) -> [(title: String, items: [BotActivityItem])] {
        var days: [(title: String, items: [BotActivityItem])] = []
        for item in items {
            let title = item.date.map { Calendar.current.isDateInToday($0) ? "Today" : $0.formatted(.dateTime.month(.abbreviated).day()) } ?? ""
            if let index = days.firstIndex(where: { $0.title == title }) {
                days[index].items.append(item)
            } else {
                days.append((title, [item]))
            }
        }
        return days
    }
}

/// One activity row. A side chat leaves the panel for its thread; a routine,
/// a file or a message opens inside it.
struct BotActivityLink: View {
    let item: BotActivityItem
    /// The row says its day as well as its time, outside a day's section.
    var dated = false
    var threadGraph: BotTaskThreadGraph?
    var onOpenThread: (String) -> Void

    var body: some View {
        let entry = BotActivityEntry(item)
        let threadCount: Int = if let task = item.task {
            threadGraph?.connectedThreadCount(for: task) ?? task.connectedThreadCount(started: [:])
        } else {
            0
        }
        let content = BotActivityRowView(
            item: item,
            row: entry,
            dated: dated,
            connectedThreadCount: threadCount
        )
        Group {
            if case let .thread(id) = entry.target {
                Button {
                    onOpenThread(id)
                } label: {
                    BotPanelOpenLabel {
                        content
                    }
                }
            } else if let destination = entry.target.flatMap({ Self.destination($0, item: item) }) {
                NavigationLink(value: destination) {
                    content
                }
            } else {
                content
            }
        }
        .listRowBackground(JazTheme.surface)
    }

    private static func destination(_ target: BotActivityEntry.Target, item: BotActivityItem) -> BotPanelDestination? {
        switch target {
        case .thread: nil
        case let .task(id): .task(id)
        case let .routine(id): .routine(id)
        case let .file(name): .file(name)
        case .message: .message(item)
        }
    }
}

private struct BotActivityRowView: View {
    let item: BotActivityItem
    let row: BotActivityEntry
    var dated: Bool
    var connectedThreadCount = 0

    var body: some View {
        // A running item's clock ticks every half minute.
        if item.isRunning {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                content(now: context.date)
            }
        } else {
            content(now: .now)
        }
    }

    private func content(now: Date) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(JazFont.ui(15, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                // A long detail shortens; the time always shows.
                HStack(spacing: 0) {
                    if let detail = row.detail, !detail.isEmpty {
                        Text(detail)
                            .foregroundStyle(row.failed ? JazTheme.danger : JazTheme.ink3)
                            .lineLimit(1)
                        Text(" · ")
                            .foregroundStyle(JazTheme.ink3)
                            .fixedSize()
                    }
                    Text(time(now: now))
                        .monospacedDigit()
                        .foregroundStyle(item.isRunning ? JazTheme.running : JazTheme.ink3)
                        .fixedSize()
                }
                .font(JazFont.ui(13))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if connectedThreadCount > 0 {
                BotTaskThreadCountBadge(count: connectedThreadCount)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func time(now: Date) -> String {
        guard let date = item.date else { return item.isRunning ? "Running" : "" }
        if item.isRunning {
            return "Running for \(ElapsedTime.compact(now.timeIntervalSince(date)))"
        }
        return dated ? BotChatTime.string(date) : date.formatted(date: .omitted, time: .shortened)
    }
}

/// A message between bots, shown in full.
struct BotMessageView: View {
    let item: BotActivityItem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let date = item.date {
                    Text(BotChatTime.string(date))
                        .font(JazFont.ui(13))
                        .foregroundStyle(JazTheme.ink3)
                }
                Text(item.text ?? "")
                    .font(JazFont.ui(16))
                    .foregroundStyle(JazTheme.ink)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .background(JazTheme.bg)
        .navigationTitle(BotActivityEntry(item).title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension [BotActivityItem] {
    var running: [BotActivityItem] {
        filter(\.isRunning)
    }

    var finished: [BotActivityItem] {
        filter { !$0.isRunning }
    }
}
