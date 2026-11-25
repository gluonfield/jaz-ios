import SwiftUI

struct BotTasksSection: View {
    let tasks: [BotTask]
    var threadGraph: BotTaskThreadGraph?
    var started: [String: [BotActivityItem]] = [:]
    var sessions: [JazSession] = []

    var body: some View {
        if !tasks.isEmpty {
            let graph = threadGraph ?? BotTaskThreadGraph(started: started, sessions: sessions)
            Section {
                ForEach(tasks) { task in
                    let summary = BotTaskRowSummary(task: task, graph: graph)
                    NavigationLink(value: BotPanelDestination.task(task.id)) {
                        HStack(spacing: 8) {
                            if summary.isRunning {
                                Circle()
                                    .fill(JazTheme.running)
                                    .frame(width: 6, height: 6)
                                    .accessibilityHidden(true)
                            }
                            Text(summary.title)
                                .font(JazFont.ui(15, weight: .medium))
                                .foregroundStyle(JazTheme.ink)
                                .lineLimit(summary.titleLineLimit)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let status = summary.status {
                                Text(status)
                                    .font(JazFont.ui(11))
                                    .foregroundStyle(JazTheme.ink3)
                                    .fixedSize()
                            }
                            if summary.connectedThreadCount > 0 {
                                BotTaskThreadCountBadge(
                                    count: summary.connectedThreadCount,
                                    isRunning: summary.isRunning
                                )
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(summary.accessibilityLabel)
                    }
                    .listRowBackground(JazTheme.surface)
                }
            } header: {
                HStack {
                    Text("Tasks")
                    Spacer()
                    Text(tasks.count, format: .number)
                        .monospacedDigit()
                }
            }
        }
    }
}

struct BotTaskThreadCountBadge: View {
    let count: Int
    var isRunning = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.triangle.branch")
                .font(.jazSystem(9, weight: .semibold))
                .accessibilityHidden(true)
            Text(count, format: .number)
                .font(JazFont.ui(11, weight: .medium))
                .monospacedDigit()
        }
        .foregroundStyle(isRunning ? JazTheme.running : JazTheme.ink3)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule()
                .fill(JazTheme.surface2)
        )
        .fixedSize()
        .accessibilityLabel("\(count) \(count == 1 ? "thread" : "threads")")
    }
}

struct BotTaskPage: View {
    let panel: BotPanel
    let taskID: Int
    var sessions: [JazSession] = []
    var onOpenThread: (String) -> Void

    var body: some View {
        List {
            if let task = panel.activity?.task(id: taskID) {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(task.displayTitle)
                            .font(JazFont.ui(16, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if task.request.trimmingCharacters(in: .whitespacesAndNewlines) != task.displayTitle {
                            Text(task.request)
                                .font(JazFont.ui(14))
                                .foregroundStyle(JazTheme.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                    if let standing = task.standing {
                        LabeledContent("Status", value: standing)
                    }
                    if let checkAt = task.checkAt, let date = ISODate.time(checkAt) {
                        LabeledContent("Check", value: date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    }
                    LabeledContent("For", value: task.recipient ?? "you")
                    if let date = ISODate.time(task.openedAt) {
                        LabeledContent("Opened", value: date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    }
                }
                .listRowBackground(JazTheme.surface)
                if let next = task.next, !next.isEmpty {
                    Section(task.status == "stopped" || task.status == "cancelled" ? "Reason" : "Next Step") {
                        Text(next)
                            .textSelection(.enabled)
                    }
                    .listRowBackground(JazTheme.surface)
                }
                if let prerequisites = task.dependsOn, !prerequisites.isEmpty {
                    Section("Prerequisites") {
                        ForEach(prerequisites, id: \.self) { id in
                            if let prerequisite = panel.activity?.task(id: id) {
                                NavigationLink(prerequisite.displayTitle, value: BotPanelDestination.task(id))
                            } else {
                                Text("Task #\(id)")
                            }
                        }
                    }
                    .listRowBackground(JazTheme.surface)
                }
                let connectedThreads = task.connectedThreads(
                    started: panel.activity?.started ?? [:],
                    sessions: sessions
                )
                if !connectedThreads.isEmpty {
                    Section {
                        ForEach(connectedThreads) { row in
                            BotTaskThreadRow(row: row, onOpenThread: onOpenThread)
                        }
                    } header: {
                        HStack {
                            Text("Threads")
                            Spacer()
                            Text(connectedThreads.count, format: .number)
                                .monospacedDigit()
                        }
                    }
                    .listRowBackground(JazTheme.surface)
                }
            } else {
                BotPanelNote(text: "This task is closed")
            }
        }
        .font(JazFont.ui(15))
        .foregroundStyle(JazTheme.ink)
        .scrollContentBackground(.hidden)
        .background(JazTheme.bg)
        .navigationTitle("Task")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct BotTaskThreadRow: View {
    let row: BotTaskConnectedThread
    var onOpenThread: (String) -> Void

    private var leadingIndent: CGFloat {
        CGFloat(row.depth) * 12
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
                            .fixedSize(horizontal: false, vertical: true)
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
