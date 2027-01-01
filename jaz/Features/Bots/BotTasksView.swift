import SwiftUI

struct BotTaskSections: View {
    let panel: BotPanel
    let page: BotThreadPage
    let onOpenThread: (String) -> Void

    var body: some View {
        ForEach(BotThreadRow.Section.allCases, id: \.self) { section in
            BotThreadSection(
                panel: panel,
                section: section,
                rows: page.threads.filter { $0.section == section },
                questions: section == .waiting ? page.questions ?? [] : [],
                onOpenThread: onOpenThread
            )
        }
    }
}

private struct BotThreadSection: View {
    let panel: BotPanel
    let section: BotThreadRow.Section
    let rows: [BotThreadRow]
    let questions: [SessionEvent]
    let onOpenThread: (String) -> Void

    @State private var disclosure: Bool?
    private var count: Int { rows.count + questions.count }
    private var history: Bool { section == .resolved || section == .stopped }
    private var expanded: Bool { disclosure ?? !history }

    var body: some View {
        Group {
            if section != .stopped || count > 0 {
                Section {
                    if expanded {
                        BotQuestions(panel: panel, events: questions)
                        ForEach(rows) { row in
                            BotThreadButton(panel: panel, row: row, onOpen: onOpenThread)
                        }
                        if count == 0 { BotPanelNote(text: emptyText) }
                    }
                } header: {
                    header
                }
                .listRowBackground(JazTheme.surface)
            }
        }
        .onChange(of: rows.first?.id) { previous, current in
            // A new result appeared above the existing history. Removing
            // the first row or paging older results keeps the user's choice.
            guard history, current != nil else { return }
            if let previous, !rows.contains(where: { $0.id == previous }) { return }
            disclosure = true
        }
    }

    private var header: some View {
        Button {
            disclosure = !expanded
        } label: {
            HStack(spacing: 6) {
                Text(section.title)
                Text(count, format: .number)
                    .monospacedDigit()
                    .fontWeight(.regular)
                    .opacity(0.7)
                Spacer()
                Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                    .font(.footnote.weight(.medium))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(section.title), \(count)")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }

    private var emptyText: String {
        switch section {
        case .waiting: "Nothing waiting on you."
        case .working: "Nothing running right now."
        case .resolved, .stopped: "No completed threads yet."
        }
    }
}

private struct BotThreadButton: View {
    let panel: BotPanel
    let row: BotThreadRow
    let onOpen: (String) -> Void
    @State private var expanded = false

    private var waiting: Bool { row.section == .waiting }

    private var title: String { row.title.trimmed.nilIfEmpty ?? "Thread" }

    private var detail: String? {
        row.description?.trimmed.nilIfEmpty ?? row.questions?.first?.permission?.questions?.first?.question
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if waiting {
                    expanded.toggle()
                } else {
                    onOpen(row.id)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(title)
                            .font(JazFont.ui(16, weight: .medium))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        Text(RelativeTime.string(from: row.updatedAt))
                            .font(JazFont.ui(12))
                            .monospacedDigit()
                            .foregroundStyle(JazTheme.ink3)
                            .fixedSize()
                    }
                    if let detail {
                        Text(detail)
                            .font(JazFont.ui(14))
                            .foregroundStyle(JazTheme.ink2)
                            .lineLimit(2)
                    }
                    if row.reviewing == true {
                        Text("Awaiting review").font(.footnote).foregroundStyle(.secondary)
                    }
                    if waiting {
                        HStack(spacing: 5) {
                            Text(expanded ? "Hide" : "Answer")
                            Image(systemName: expanded ? "chevron.down" : "chevron.forward").font(.caption2)
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(JazTheme.ink2)
                        .padding(.top, 3)
                    }
                }
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue([detail, row.reviewing == true ? "Awaiting review" : nil, RelativeTime.string(from: row.updatedAt)]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint(waiting ? (expanded ? "Hide questions" : "Answer questions") : "Open thread")

            if waiting && expanded {
                BotQuestions(panel: panel, events: row.questions ?? [])
                Button {
                    onOpen(row.id)
                } label: {
                    HStack(spacing: 5) {
                        Text("Open thread")
                        Image(systemName: "arrow.up.right").font(.caption)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open thread")
            }
        }
    }
}

private struct BotQuestions: View {
    let panel: BotPanel
    let events: [SessionEvent]
    @Environment(ConnectionStore.self) private var connection

    var body: some View {
        ForEach(events) { event in
            if let permission = event.permission {
                if connection.canWriteWorkspace {
                    PermissionCard(event: event, permission: permission, onAnswered: {
                        await panel.load(.tasks)
                    })
                } else {
                    ForEach(permission.questions ?? []) { question in
                        Text(question.question).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
