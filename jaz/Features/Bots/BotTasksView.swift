import SwiftUI

struct BotTaskSections: View {
    let panel: BotPanel
    let page: BotThreadPage
    let onOpenThread: (String) -> Void

    @State private var folded: Set<BotThreadRow.Section> = [.resolved, .stopped]

    var body: some View {
        ForEach(BotThreadRow.Section.allCases, id: \.self) { section in
            let rows = page.threads.filter { $0.section == section }
            let questions = section == .waiting ? page.questions ?? [] : []
            let count = rows.count + questions.count
            if section != .stopped || count > 0 {
                Section {
                    if !folded.contains(section) {
                        if !questions.isEmpty {
                            BotQuestions(panel: panel, events: questions)
                        }
                        ForEach(rows) { row in
                            BotThreadButton(panel: panel, row: row, onOpen: onOpenThread)
                        }
                        if count == 0 {
                            BotPanelNote(text: emptyText(section))
                        }
                    }
                } header: {
                    Button {
                        if folded.remove(section) == nil { folded.insert(section) }
                    } label: {
                        HStack {
                            BotPanelCountHeader(title: section.title, count: count)
                            Spacer()
                            Image(systemName: folded.contains(section) ? "chevron.forward" : "chevron.down")
                                .font(.footnote.weight(.medium))
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(section.title), \(count)")
                    .accessibilityValue(folded.contains(section) ? "Collapsed" : "Expanded")
                }
                .listRowBackground(JazTheme.surface)
            }
        }
        .onChange(of: page.threads) { previous, current in
            // Reveal new history without reopening a group on every poll.
            for section in [BotThreadRow.Section.resolved, .stopped] {
                guard let first = current.first(where: { $0.section == section }) else { continue }
                let old = previous.first { $0.section == section }
                guard old?.id != first.id else { continue }
                if let old, !current.contains(where: { $0.id == old.id && $0.section == section }) { continue }
                folded.remove(section)
            }
        }
    }

    private func emptyText(_ section: BotThreadRow.Section) -> String {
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
