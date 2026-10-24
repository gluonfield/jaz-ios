import SwiftUI

struct BotTasksSection: View {
    let tasks: [BotTask]

    var body: some View {
        Section {
            if tasks.isEmpty {
                BotPanelNote(text: "No open tasks")
            }
            ForEach(tasks) { task in
                NavigationLink(value: BotPanelDestination.task(task.id)) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.request)
                            .font(JazFont.ui(15, weight: .medium))
                            .foregroundStyle(JazTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(task.standing)
                            .font(JazFont.ui(13))
                            .foregroundStyle(JazTheme.ink2)
                        if let next = task.next, !next.isEmpty {
                            Text(next)
                                .font(JazFont.ui(13))
                                .foregroundStyle(JazTheme.ink3)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)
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
                    LabeledContent("Status", value: task.standing)
                    LabeledContent("For", value: task.recipient ?? "you")
                    if let date = ISODate.time(task.openedAt) {
                        LabeledContent("Opened", value: date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    }
                }
                .listRowBackground(JazTheme.surface)
                if let next = task.next, !next.isEmpty {
                    Section("Next Step") {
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
                            VStack(alignment: .leading, spacing: 6) {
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
    var onOpenThread: (String) -> Void

    var body: some View {
        ForEach(panel.activity?.started?[parentID] ?? []) { item in
            VStack(alignment: .leading, spacing: 6) {
                BotActivityLink(item: item, onOpenThread: onOpenThread)
                if let id = item.threadID {
                    BotTaskStartedThreads(panel: panel, parentID: id, onOpenThread: onOpenThread)
                }
            }
            .padding(.leading, 12)
        }
    }
}
