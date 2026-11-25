import SwiftUI

struct BotTasksSection: View {
    let tasks: [BotTask]

    var body: some View {
        if !tasks.isEmpty {
            Section {
                ForEach(tasks) { task in
                    NavigationLink(value: BotPanelDestination.task(task.id)) {
                        HStack(spacing: 8) {
                            Text(task.displayTitle)
                                .font(JazFont.ui(15, weight: .medium))
                                .foregroundStyle(JazTheme.ink)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let standing = task.standing {
                                Text(standing)
                                    .font(JazFont.ui(11))
                                    .foregroundStyle(JazTheme.ink3)
                                    .fixedSize()
                            }
                        }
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
                        if task.request != task.displayTitle {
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
        case let .direct(thread):
            threadButton(
                id: thread.id,
                title: thread.displayTitle,
                status: thread.label,
                statusColor: thread.isFailed ? JazTheme.danger : thread.isWorking ? JazTheme.running : JazTheme.ink3
            )
        case let .started(item):
            BotActivityLink(item: item, onOpenThread: onOpenThread)
                .padding(.leading, leadingIndent)
        case let .session(session):
            threadButton(
                id: session.id,
                title: session.displayTitle,
                status: session.taskThreadLabel,
                statusColor: session.status == "error" ? JazTheme.danger : session.status == "running" ? JazTheme.running : JazTheme.ink3
            )
        }
    }

    private func threadButton(
        id: String,
        title: String,
        status: String,
        statusColor: Color
    ) -> some View {
        Button {
            onOpenThread(id)
        } label: {
            BotPanelOpenLabel {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(JazFont.ui(15, weight: .medium))
                        .foregroundStyle(JazTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(status)
                        .font(JazFont.ui(13))
                        .foregroundStyle(statusColor)
                }
                .padding(.vertical, 2)
            }
            .contentShape(Rectangle())
        }
        .padding(.leading, leadingIndent)
        .listRowBackground(JazTheme.surface)
    }
}

private extension JazSession {
    var taskThreadLabel: String {
        if archived == true {
            return "Archived"
        }
        switch status {
        case "running", "interrupted": return "Working"
        case "error": return "Failed"
        default: return completedAt != nil ? "Finished" : "Not started"
        }
    }
}
