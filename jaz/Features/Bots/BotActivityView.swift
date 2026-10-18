import SwiftUI

/// What a bot is doing and did, as the desktop's Activity tab: what runs now,
/// then each day's side chats, routine runs, messages with other bots and
/// changes to its files, newest first.
struct BotActivitySections: View {
    let bot: Bot
    let panel: BotPanel
    var onOpenThread: (String) -> Void

    var body: some View {
        if let items = panel.activity {
            let running = items.filter(\.isRunning)
            let days = Self.days(items.filter { !$0.isRunning })
            if running.isEmpty && days.isEmpty {
                BotPanelNote(text: "\(bot.name)'s side chats, routine runs and messages show up here.")
            } else {
                if !running.isEmpty {
                    Section("Now") {
                        ForEach(running, content: row)
                    }
                }
                ForEach(days, id: \.title) { day in
                    Section(day.title) {
                        ForEach(day.items, content: row)
                    }
                }
            }
        } else {
            BotPanelLoading(panel: panel)
        }
    }

    /// A side chat leaves the panel for its thread; a routine, a file or a
    /// message opens inside it.
    private func row(_ item: BotActivityItem) -> some View {
        let entry = BotActivityEntry(item)
        let content = BotActivityRowView(item: item, row: entry)
        return Group {
            if case let .thread(id) = entry.target {
                Button {
                    onOpenThread(id)
                } label: {
                    content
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
        case let .routine(id): .routine(id)
        case let .file(name): .file(name)
        case .message: .message(item)
        }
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

private struct BotActivityRowView: View {
    let item: BotActivityItem
    let row: BotActivityEntry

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
        VStack(alignment: .leading, spacing: 2) {
            Text(row.title)
                .font(JazFont.ui(15, weight: .medium))
                .foregroundStyle(JazTheme.ink)
                .lineLimit(1)
            if let detail = row.detail, !detail.isEmpty {
                Text(detail)
                    .font(JazFont.ui(13))
                    .foregroundStyle(row.failed ? JazTheme.danger : JazTheme.ink2)
                    .lineLimit(2)
            }
            Text(time(now: now))
                .font(JazFont.ui(13))
                .monospacedDigit()
                .foregroundStyle(item.isRunning ? JazTheme.running : JazTheme.ink3)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func time(now: Date) -> String {
        guard let date = item.date else { return item.isRunning ? "Running" : "" }
        if item.isRunning {
            return "Running for \(ElapsedTime.compact(now.timeIntervalSince(date)))"
        }
        return date.formatted(date: .omitted, time: .shortened)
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

/// A tab of the bot panel not loaded yet: loading, or why it could not load
/// and a way to try again.
struct BotPanelLoading: View {
    let panel: BotPanel

    var body: some View {
        Section {
            if let error = panel.loadError {
                ErrorNotice(
                    message: "Couldn't load: \(error)",
                    action: ErrorNoticeAction(label: "Try again", systemImage: "arrow.clockwise") {
                        Task { await panel.reload() }
                    }
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
        }
        .listRowBackground(Color.clear)
    }
}

/// What an empty tab of the bot panel says.
struct BotPanelNote: View {
    var text: String

    var body: some View {
        Section {
            Text(text)
                .font(JazFont.ui(14))
                .foregroundStyle(JazTheme.ink3)
                .listRowBackground(Color.clear)
        }
    }
}
