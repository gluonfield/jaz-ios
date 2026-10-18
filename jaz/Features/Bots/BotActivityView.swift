import SwiftUI

/// What a bot is doing and did, as the desktop's Activity tab: what runs now,
/// then each day's side chats, routine runs, messages with other bots and
/// changes to its files, newest first.
struct BotActivitySections: View {
    let bot: Bot
    var onOpenThread: (String) -> Void

    @Environment(BotStore.self) private var bots

    var body: some View {
        if let items = bots.activity[bot.id] {
            let running = items.filter(\.isRunning)
            let days = Self.days(items.filter { !$0.isRunning })
            if running.isEmpty && days.isEmpty {
                BotPanelNote(text: "\(bot.name)'s side chats, routine runs and messages show up here.")
            } else {
                if !running.isEmpty {
                    Section("Now") {
                        ForEach(Array(running.enumerated()), id: \.offset) { _, item in
                            row(item)
                        }
                    }
                }
                ForEach(days, id: \.title) { day in
                    Section(day.title) {
                        ForEach(Array(day.items.enumerated()), id: \.offset) { _, item in
                            row(item)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ item: BotActivityItem) -> some View {
        let row = BotActivityEntry(item)
        let content = BotActivityRowView(item: item, row: row)
        switch row.target {
        case let .thread(id):
            Button {
                onOpenThread(id)
            } label: {
                content
            }
            .listRowBackground(JazTheme.surface)
        case let .routine(id):
            NavigationLink(value: BotPanelDestination.routine(id)) {
                content
            }
            .listRowBackground(JazTheme.surface)
        case let .file(name):
            NavigationLink(value: BotPanelDestination.file(name)) {
                content
            }
            .listRowBackground(JazTheme.surface)
        case .message:
            NavigationLink(value: BotPanelDestination.message(item)) {
                content
            }
            .listRowBackground(JazTheme.surface)
        case nil:
            content
                .listRowBackground(JazTheme.surface)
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
        TimelineView(.periodic(from: .now, by: item.isRunning ? 30 : 86_400)) { context in
            content(now: context.date)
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
            return "Running for \(Self.duration(now.timeIntervalSince(date)))"
        }
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// Seconds, then minutes, then hours, as the desktop's `formatDuration`.
    private static func duration(_ interval: TimeInterval) -> String {
        let seconds = max(1, Int(interval))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h"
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
