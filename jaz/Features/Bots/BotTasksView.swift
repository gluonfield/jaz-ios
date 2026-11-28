import SwiftUI

/// A bot's tasks under their states, as the desktop lists them: Waiting for
/// you, In progress, Queued, Done, Stopped. A state with no task is left out.
struct BotTaskSections: View {
    let tasks: [BotTaskListing]
    /// How many tasks a state that is over shows before it leads to all of
    /// them; nil shows every one.
    var overLimit: Int?

    var body: some View {
        ForEach(BotTaskSection.sections(tasks)) { section in
            let shown = section.group.isOver ? overLimit ?? section.tasks.count : section.tasks.count
            Section {
                ForEach(section.tasks.prefix(shown)) { listing in
                    NavigationLink(value: BotPanelDestination.task(listing.id)) {
                        BotTaskRow(listing: listing)
                    }
                }
                if section.tasks.count > shown {
                    NavigationLink(value: BotPanelDestination.activity) {
                        Text("Show all")
                            .font(JazFont.ui(15))
                            .foregroundStyle(JazTheme.ink2)
                    }
                }
            } header: {
                BotPanelCountHeader(
                    title: section.group.title,
                    count: section.tasks.count,
                    tint: section.group == .waitingForYou ? JazTheme.accentStrong : nil
                )
            }
            .listRowBackground(JazTheme.surface)
        }
    }
}

/// A task's whole name, wrapping as it needs; under it only a state that
/// says more than its group does, and beside it when a closed task closed.
private struct BotTaskRow: View {
    let listing: BotTaskListing

    /// Room for a whole name; an old task named by its request stops here.
    private static let titleLines = 5

    var body: some View {
        let state = listing.task.state
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(listing.task.displayTitle)
                    .font(JazFont.ui(15))
                    .foregroundStyle(state.group.isOver ? JazTheme.ink2 : JazTheme.ink)
                    .lineLimit(Self.titleLines)
                    .multilineTextAlignment(.leading)
                if state.saysMoreThanGroup {
                    Text(state.label)
                        .font(JazFont.ui(13))
                        .foregroundStyle(JazTheme.ink3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let closedAt = listing.closedAt {
                Text(BotTaskTime.closed(closedAt))
                    .font(JazFont.ui(13))
                    .monospacedDigit()
                    .foregroundStyle(JazTheme.ink3)
                    .fixedSize()
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// When a task closed: the time today, otherwise the day.
private enum BotTaskTime {
    static func closed(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// A task at a glance, as the desktop's: its name and state, its latest note
/// or what was asked in a couple of lines, and its threads to open. Text
/// that says more stays behind Full details.
struct BotTaskPage: View {
    let panel: BotPanel
    let taskID: Int
    var sessions: [JazSession] = []
    var onOpenThread: (String) -> Void

    @State private var showsFullDetails = false

    var body: some View {
        List {
            if let listing = panel.activity?.tasks.first(where: { $0.id == taskID }) {
                let task = listing.task
                summary(listing)
                let threads = task.connectedThreads(
                    started: panel.activity?.started ?? [:],
                    sessions: sessions
                )
                if !threads.isEmpty {
                    Section {
                        ForEach(threads) { row in
                            BotTaskThreadRow(row: row, onOpenThread: onOpenThread)
                        }
                    } header: {
                        BotPanelCountHeader(title: "Threads", count: threads.count)
                            .foregroundStyle(JazTheme.ink3)
                    }
                    .listRowBackground(JazTheme.surface)
                }
                if let prerequisites = task.dependsOn, !prerequisites.isEmpty {
                    Section {
                        ForEach(prerequisites, id: \.self) { id in
                            if let prerequisite = panel.activity?.tasks.first(where: { $0.id == id }) {
                                NavigationLink(prerequisite.task.displayTitle, value: BotPanelDestination.task(id))
                            } else {
                                Text("Task #\(id)")
                            }
                        }
                    } header: {
                        Text("Prerequisites")
                            .foregroundStyle(JazTheme.ink3)
                    }
                    .listRowBackground(JazTheme.surface)
                }
                fullDetails(task)
            } else {
                BotPanelNote(text: "This task is closed")
            }
        }
        .font(JazFont.ui(15))
        .foregroundStyle(JazTheme.ink)
        .listSectionSpacing(.compact)
        .scrollContentBackground(.hidden)
        .background(JazTheme.bg)
        .navigationTitle("Task")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The name, its state, and the task in a couple of lines, on the page
    /// itself.
    private func summary(_ listing: BotTaskListing) -> some View {
        let task = listing.task
        let state = task.state
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(task.displayTitle)
                    .font(JazFont.ui(22, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text(listing.closedAt.map { "\(state.label) · \(BotChatTime.string($0))" } ?? state.label)
                    .font(JazFont.ui(14, weight: state.group == .waitingForYou ? .medium : .regular))
                    .foregroundStyle(state.group == .waitingForYou ? JazTheme.accentStrong : JazTheme.ink3)
                if let brief = task.brief {
                    Text(brief)
                        .font(JazFont.ui(16))
                        .foregroundStyle(JazTheme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }
            }
            // In line with the cards' text below.
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            .listRowBackground(Color.clear)
        }
    }

    /// The task's texts in full and its dates, closed until asked for.
    private func fullDetails(_ task: BotTask) -> some View {
        Section {
            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    showsFullDetails.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Text("Full details")
                        .foregroundStyle(JazTheme.ink2)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.jazSystem(13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showsFullDetails ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .accessibilityValue(showsFullDetails ? "Expanded" : "Collapsed")
            if showsFullDetails {
                ForEach(task.fullDetails) { detail in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(detail.heading)
                            .font(JazFont.ui(13, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                        Text(detail.text)
                            .foregroundStyle(JazTheme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
                LabeledContent("For", value: task.recipient ?? "you")
                if let date = ISODate.time(task.openedAt) {
                    LabeledContent("Opened", value: BotChatTime.string(date))
                }
                if let date = ISODate.time(task.checkAt) {
                    LabeledContent("Next check", value: BotChatTime.string(date))
                }
            }
        }
        .listRowBackground(JazTheme.surface)
    }
}

private struct BotTaskThreadRow: View {
    let row: BotTaskConnectedThread
    var onOpenThread: (String) -> Void

    private var leadingIndent: CGFloat {
        CGFloat(min(row.depth, 4)) * 12
    }

    var body: some View {
        switch row.presentation {
        case let .thread(thread):
            Button {
                onOpenThread(thread.id)
            } label: {
                BotPanelOpenLabel {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(thread.displayTitle)
                            .font(JazFont.ui(15, weight: .medium))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(thread.label)
                            .font(JazFont.ui(13))
                            .foregroundStyle(thread.isFailed ? JazTheme.danger : thread.isWorking ? JazTheme.running : JazTheme.ink3)
                    }
                    .padding(.vertical, 2)
                }
                .contentShape(Rectangle())
            }
            .padding(.leading, leadingIndent)
        case let .started(item):
            BotActivityLink(item: item, onOpenThread: onOpenThread)
                .padding(.leading, leadingIndent)
        }
    }
}
