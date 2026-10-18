import SwiftUI
import UIKit

/// A bot's routines grouped by how often they run, as the desktop's Routines
/// tab; each opens its details.
struct BotRoutineSections: View {
    let bot: Bot

    @Environment(BotStore.self) private var bots

    var body: some View {
        if let routines = bots.routines[bot.id] {
            if routines.isEmpty {
                BotPanelNote(text: "Ask \(bot.name) to schedule something.")
            } else {
                ForEach(RoutineCadence.allCases, id: \.self) { cadence in
                    let list = routines.filter { $0.cadence == cadence }
                    if !list.isEmpty {
                        Section(cadence.rawValue) {
                            ForEach(list) { routine in
                                NavigationLink(value: BotPanelDestination.routine(routine.id)) {
                                    BotRoutineRow(routine: routine)
                                }
                                .listRowBackground(JazTheme.surface)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct BotRoutineRow: View {
    let routine: BotRoutine

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: routine.cadence.symbol)
                .font(.jazSystem(15, weight: .medium))
                .foregroundStyle(JazTheme.ink2)
                .frame(width: 36, height: 36)
                .background(Circle().fill(JazTheme.surface2))
            VStack(alignment: .leading, spacing: 2) {
                Text(routine.name)
                    .font(JazFont.ui(15, weight: .medium))
                    .foregroundStyle(routine.isPaused ? JazTheme.ink3 : JazTheme.ink)
                    .lineLimit(1)
                Text(status)
                    .font(JazFont.ui(13))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// Why it waits, whether it is paused, how its last run went, and when it
    /// runs, as one line.
    private var status: AttributedString {
        var line = AttributedString()
        if routine.blocked != nil {
            line += Self.part("Not starting · ", JazTheme.danger)
        }
        if routine.isPaused {
            line += Self.part("Paused · ", JazTheme.ink3)
        }
        switch routine.lastRunStatus {
        case .starting:
            line += Self.part("Queued · ", JazTheme.running)
        case .running:
            line += Self.part("Running now · ", JazTheme.running)
        case .error:
            line += Self.part("Last run failed · ", JazTheme.danger)
        case .ok, .cancelled, .skipped, .other, nil:
            break
        }
        var when = routine.when
        if when.isEmpty, let next = ISODate.time(routine.nextRunAt) {
            when = "Next \(BotChatTime.string(next))"
        }
        line += Self.part(when, JazTheme.ink3)
        return line
    }

    private static func part(_ text: String, _ color: Color) -> AttributedString {
        var part = AttributedString(text)
        part.foregroundColor = color
        return part
    }
}

extension RoutineCadence {
    var symbol: String {
        switch self {
        case .throughTheDay: "repeat"
        case .daily: "sun.max"
        case .weekdays: "briefcase"
        case .weekly: "calendar"
        case .onArrival: "bolt"
        case .other: "clock"
        }
    }
}

/// One routine: what it does, when and where it runs, how its recent runs
/// went, and the actions on it.
struct BotRoutineDetailView: View {
    let bot: Bot
    let routineID: String
    var onOpenThread: (String) -> Void

    @Environment(BotStore.self) private var bots
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.dismiss) private var dismiss

    @State private var acting = false
    @State private var confirmingDelete = false

    private var routine: BotRoutine? {
        bots.routines[bot.id]?.first { $0.id == routineID }
    }

    var body: some View {
        Group {
            if let routine {
                content(routine)
            }
        }
        .background(JazTheme.bg)
        .navigationTitle(routine?.name ?? "Routine")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: routineID) {
            await bots.pollRunsUntilCancelled(routineID: routineID)
        }
        // A routine deleted here or by its bot closes its page.
        .onChange(of: routine == nil) { _, gone in
            if gone {
                dismiss()
            }
        }
    }

    private func content(_ routine: BotRoutine) -> some View {
        let runs = bots.runs[routineID] ?? []
        return List {
            if let blocked = routine.blocked {
                Section {
                    Text(blocked)
                        .font(JazFont.ui(14))
                        .foregroundStyle(JazTheme.danger)
                        .listRowBackground(JazTheme.surface)
                }
            }
            if let prompt = routine.prompt, !prompt.isEmpty {
                Section {
                    Text(prompt)
                        .font(JazFont.ui(15))
                        .foregroundStyle(JazTheme.ink)
                        .textSelection(.enabled)
                        .listRowBackground(JazTheme.surface)
                }
            }
            Section {
                fact("Runs", runsText(routine))
                fact("If missed", routine.catchesUp ? "Catches up with one run" : "Skips it")
                fact("Works in", routine.thread == "main" ? "\(bot.name)'s chat" : "A side chat of its own")
                if routine.isWebhook {
                    HStack {
                        Text("Webhook")
                            .foregroundStyle(JazTheme.ink3)
                        Spacer()
                        Button("Copy URL") {
                            UIPasteboard.general.string = "\(connection.baseURL)/v1/hooks/\(routine.id)"
                        }
                    }
                    .font(JazFont.ui(15))
                }
            }
            .listRowBackground(JazTheme.surface)
            if !runs.isEmpty {
                Section("Recent runs") {
                    ForEach(runs.prefix(8)) { run in
                        runRow(run)
                    }
                }
                .listRowBackground(JazTheme.surface)
            }
            Section {
                Button("Run now") {
                    act { await bots.runRoutine(routine, botID: bot.id) }
                }
                Button(routine.isPaused ? "Resume" : "Pause") {
                    act { await bots.toggleRoutine(routine, botID: bot.id) }
                }
                Button("Delete", role: .destructive) {
                    confirmingDelete = true
                }
            }
            .disabled(acting)
            .listRowBackground(JazTheme.surface)
        }
        .scrollContentBackground(.hidden)
        .confirmationDialog("Delete \(routine.name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                act { await bots.deleteRoutine(routine, botID: bot.id) }
            }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(JazTheme.ink3)
                .frame(width: 84, alignment: .leading)
            Text(value)
                .foregroundStyle(JazTheme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(JazFont.ui(15))
        .accessibilityElement(children: .combine)
    }

    private func runsText(_ routine: BotRoutine) -> String {
        let timing = routine.timing.isEmpty ? routine.schedule?.expr ?? "" : routine.timing
        guard !routine.isPaused, let next = ISODate.time(routine.nextRunAt) else { return timing }
        return "\(timing) · next \(BotChatTime.string(next))"
    }

    /// A run that worked in a side chat opens it; one in the bot's own chat
    /// is already there.
    @ViewBuilder
    private func runRow(_ run: RoutineRun) -> some View {
        let line = HStack(spacing: 10) {
            Text(run.status.label)
                .foregroundStyle(Self.color(run.status))
                .frame(width: 64, alignment: .leading)
            Text(run.date.map(BotChatTime.string) ?? "")
                .monospacedDigit()
                .foregroundStyle(JazTheme.ink3)
            if let error = run.error, !error.isEmpty {
                Text(error)
                    .foregroundStyle(JazTheme.danger)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .font(JazFont.ui(14))
        if let thread = run.threadID, thread != bot.id {
            Button {
                onOpenThread(thread)
            } label: {
                line
            }
        } else {
            line
        }
    }

    private static func color(_ status: RunStatus) -> Color {
        switch status {
        case .starting, .running: JazTheme.running
        case .error: JazTheme.danger
        case .ok: JazTheme.ink2
        case .cancelled, .skipped, .other: JazTheme.ink3
        }
    }

    private func act(_ action: @escaping () async -> Void) {
        acting = true
        Task {
            await action()
            acting = false
        }
    }
}
