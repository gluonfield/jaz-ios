import SwiftUI

/// Recursive `parent -> child` thread row displaying state badge, worker progress,
/// todo progress bar/items, PR/branch pill, and child tally.
struct ProjectOverviewThreadTreeRow: View {
    let thread: ProjectOverviewThread
    let depth: Int
    let onSelect: (String) -> Void

    @State private var showAllTodos = false

    private var indent: CGFloat {
        CGFloat(min(depth, 4)) * 18
    }

    private var stateTint: Color {
        switch thread.stateKind {
        case .working:
            JazTheme.primary
        case .needsAttention:
            JazTheme.danger
        case .readyForReview:
            .green
        case .resolved:
            JazTheme.ink3
        case .idle:
            JazTheme.ink2
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                onSelect(thread.id)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    if depth > 0 {
                        Rectangle()
                            .fill(JazTheme.border)
                            .frame(width: 2)
                            .padding(.vertical, 2)
                    }

                    Circle()
                        .fill(stateTint)
                        .frame(width: 8, height: 8)
                        .padding(.top, 6)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(thread.displayTitle)
                                .font(JazFont.ui(14, weight: depth == 0 ? .semibold : .medium))
                                .foregroundStyle(JazTheme.ink)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)

                            if thread.unread {
                                Circle()
                                    .fill(JazTheme.primary)
                                    .frame(width: 6, height: 6)
                            }

                            Spacer(minLength: 4)

                            Text(thread.stateKind.label)
                                .font(JazFont.ui(11, weight: .medium))
                                .foregroundStyle(stateTint)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(stateTint.opacity(0.12)))
                        }

                        if let workerLine = thread.worker?.summaryLine {
                            HStack(spacing: 6) {
                                if thread.worker?.isWorking == true {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                                Text(workerLine)
                                    .font(JazFont.ui(12))
                                    .foregroundStyle(JazTheme.ink2)
                                    .lineLimit(1)
                            }
                        }

                        if thread.todo.hasProgress {
                            ProjectTodoProgressView(todo: thread.todo, expanded: $showAllTodos)
                        }

                        metadataLine
                    }
                }
                .padding(.leading, 14 + indent)
                .padding(.trailing, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !thread.children.isEmpty {
                ForEach(thread.children) { child in
                    Divider()
                        .overlay(JazTheme.border.opacity(0.6))
                        .padding(.leading, 14 + indent + 18)
                    ProjectOverviewThreadTreeRow(thread: child, depth: depth + 1, onSelect: onSelect)
                }
            }
        }
    }

    @ViewBuilder
    private var metadataLine: some View {
        let parts: [String] = {
            var list: [String] = []
            for repo in thread.gitRepos ?? [] {
                if let branch = repo.branch?.trimmed.nilIfEmpty {
                    list.append(branch)
                }
                if let pr = repo.prNumber, pr > 0 {
                    list.append("PR #\(pr)")
                }
            }
            if let tally = thread.childTally, tally.total > 0 {
                list.append("\(tally.done)/\(tally.total) subtasks")
            }
            if let updated = thread.updatedAt?.trimmed.nilIfEmpty {
                list.append(RelativeTime.string(from: updated, suffix: true))
            }
            return list
        }()
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(JazFont.ui(11))
                .foregroundStyle(JazTheme.ink3)
                .lineLimit(1)
        }
    }
}

struct ProjectTodoProgressView: View {
    let todo: ProjectTodoProgress
    var expanded: Binding<Bool>?

    private var totalCount: Int {
        max(todo.total, todo.items.count)
    }

    private var fraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(1, max(0, Double(todo.completed) / Double(totalCount)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ProgressView(value: fraction)
                    .tint(JazTheme.primary)
                    .frame(maxWidth: 72)

                Text("\(todo.completed)/\(totalCount)")
                    .font(JazFont.mono(11))
                    .foregroundStyle(JazTheme.ink2)

                if let active = todo.activeItem {
                    Text(active.content)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(1)
                } else if let explanation = todo.explanation?.trimmed.nilIfEmpty {
                    Text(explanation)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if let expanded, todo.items.count > 1 {
                    Button {
                        expanded.wrappedValue.toggle()
                    } label: {
                        Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(JazTheme.ink3)
                    }
                    .buttonStyle(.plain)
                }
            }

            if expanded?.wrappedValue == true {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(todo.items) { item in
                        HStack(spacing: 6) {
                            Image(systemName: todoIcon(for: item.status))
                                .font(.system(size: 11))
                                .foregroundStyle(todoTint(for: item.status))
                            Text(item.content)
                                .font(JazFont.ui(12))
                                .foregroundStyle(item.status == "completed" ? JazTheme.ink3 : JazTheme.ink2)
                                .strikethrough(item.status == "completed")
                                .lineLimit(2)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func todoIcon(for status: String) -> String {
        switch status {
        case "completed":
            "checkmark.circle.fill"
        case "in_progress":
            "circle.inset.filled"
        default:
            "circle"
        }
    }

    private func todoTint(for status: String) -> Color {
        switch status {
        case "completed":
            .green
        case "in_progress":
            JazTheme.primary
        default:
            JazTheme.ink3
        }
    }
}
