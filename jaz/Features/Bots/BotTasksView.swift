import SwiftUI

struct BotTasksSection: View {
    let tasks: [BotTask]

    var body: some View {
        if !tasks.isEmpty {
            Section {
                ForEach(tasks) { task in
                    NavigationLink(value: BotPanelDestination.task(task.id)) {
                        HStack(spacing: 8) {
                            Text(task.request)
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
    var onOpenThread: (String) -> Void

    var body: some View {
        List {
            if let task = panel.activity?.owed?.first(where: { $0.id == taskID }) {
                Section {
                    Text(task.request)
                        .font(JazFont.ui(16, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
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
                    Section(task.status == "stopped" ? "Reason" : "Next Step") {
                        Text(next)
                            .textSelection(.enabled)
                    }
                    .listRowBackground(JazTheme.surface)
                }
                if let prerequisites = task.dependsOn, !prerequisites.isEmpty {
                    Section("Prerequisites") {
                        ForEach(prerequisites, id: \.self) { id in
                            if let prerequisite = panel.activity?.owed?.first(where: { $0.id == id }) {
                                NavigationLink(prerequisite.request, value: BotPanelDestination.task(id))
                            } else {
                                Text("Task #\(id)")
                            }
                        }
                    }
                    .listRowBackground(JazTheme.surface)
                }
                if let threads = task.threads, !threads.isEmpty {
                    Section("Workers") {
                        ForEach(threads) { thread in
                            Button {
                                onOpenThread(thread.id)
                            } label: {
                                BotPanelOpenLabel {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(thread.title)
                                            .foregroundStyle(JazTheme.ink)
                                        Text(thread.label)
                                            .font(JazFont.ui(13))
                                            .foregroundStyle(JazTheme.ink3)
                                    }
                                }
                            }
                            BotTaskStartedThreads(panel: panel, parentID: thread.id, onOpenThread: onOpenThread)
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

private struct BotTaskStartedThreads: View {
    let panel: BotPanel
    let parentID: String
    var indent: CGFloat = 12
    var onOpenThread: (String) -> Void

    var body: some View {
        ForEach(panel.activity?.started?[parentID] ?? []) { item in
            BotActivityLink(item: item, onOpenThread: onOpenThread)
                .padding(.leading, indent)
            if let id = item.threadID {
                BotTaskStartedThreads(panel: panel, parentID: id, indent: indent + 12, onOpenThread: onOpenThread)
            }
        }
    }
}
