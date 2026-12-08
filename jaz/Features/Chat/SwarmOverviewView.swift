import SwiftUI

struct SwarmOverviewView: View {
    @Environment(ConnectionStore.self) private var connection
    let sessionID: String
    let overview: SwarmOverview?
    @State private var history: [SwarmMessage] = []
    @State private var loadingOlder = false
    @State private var loadFailed = false

    private var messages: [SwarmMessage] {
        let merged = Dictionary((history + (overview?.messages ?? [])).map { ($0.seq, $0) }, uniquingKeysWith: { _, latest in latest })
        return merged.values.sorted { $0.seq > $1.seq }
    }

    var body: some View {
        Group {
            if let overview {
                let feed = messages
                List {
                    if let plan = overview.plan {
                        Section("Goal") {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(plan.goal.title, systemImage: plan.done == true ? "checkmark.circle.fill" : "target")
                                    .font(.headline)
                                if let detail = plan.goal.line, !detail.isEmpty {
                                    Text(detail).foregroundStyle(.secondary)
                                }
                            }
                        }
                        ForEach(Array((plan.groups ?? []).enumerated()), id: \.offset) { _, group in
                            Section(group.title) {
                                ForEach(Array(group.tasks.enumerated()), id: \.offset) { _, task in
                                    HStack(alignment: .top) {
                                        Image(systemName: task.done == true ? "checkmark.circle.fill" : "circle")
                                            .accessibilityLabel(task.done == true ? "Complete" : "Open")
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(task.title)
                                            if let member = task.member {
                                                Text("@\(member)").font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Section("Members") {
                        ForEach(overview.members, id: \.threadID) { member in
                            memberRow(member)
                        }
                    }

                    Section("Board") {
                        if feed.isEmpty {
                            Text("No posts yet").foregroundStyle(.secondary)
                        }
                        ForEach(feed, id: \.seq) { message in
                            VStack(alignment: .leading, spacing: 6) {
                                stamp(message)
                                Text(message.text).textSelection(.enabled)
                            }
                        }
                        if let before = beforeGap(in: feed) {
                            Button(loadFailed ? "Retry loading older posts" : "Load older posts") {
                                Task { await loadOlder(before: before) }
                            }
                            .disabled(loadingOlder)
                        }
                    }

                    let captures = feed.filter { $0.screenshots?.isEmpty == false }
                    if !captures.isEmpty {
                        Section("Screenshots") {
                            ForEach(captures, id: \.seq) { message in
                                VStack(alignment: .leading, spacing: 8) {
                                    stamp(message)
                                    ForEach(Array((message.screenshots ?? []).enumerated()), id: \.offset) { index, path in
                                        SwarmScreenshotView(
                                            sessionID: sessionID, sequence: message.seq, index: index, path: path
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
                .navigationTitle(overview.title.isEmpty ? "Swarm overview" : overview.title)
                .onChange(of: overview.messages) { previous, _ in
                    history = Array(Dictionary((history + previous).map { ($0.seq, $0) }, uniquingKeysWith: { _, recent in recent }).values)
                }
            } else {
                ContentUnavailableView("Swarm unavailable", systemImage: "point.3.connected.trianglepath.dotted")
                    .navigationTitle("Swarm overview")
            }
        }
        .onChange(of: overview == nil) { _, unavailable in
            if unavailable { history = [] }
        }
    }

    private func memberRow(_ member: SwarmMember) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 5) {
                Text("@\(member.name)").font(.callout.weight(.medium))
                Text([member.agent, member.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            }
            Spacer(minLength: 8)
            Text(member.state.rawValue.capitalized)
                .font(.caption.weight(.medium))
                .foregroundStyle(member.state == .working ? Color.primary : Color.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func stamp(_ message: SwarmMessage) -> some View {
        HStack(spacing: 8) {
            Text(message.author).fontWeight(.semibold)
            if let date = ISODate.parse(message.at) {
                Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .monospacedDigit()
    }

    private func beforeGap(in feed: [SwarmMessage]) -> Int? {
        for (index, message) in feed.enumerated() where message.seq > 1 {
            let next = index + 1
            if next == feed.count || feed[next].seq != message.seq - 1 {
                return message.seq
            }
        }
        return nil
    }

    private func loadOlder(before: Int) async {
        guard !loadingOlder, let api = connection.repository?.swarmAPI else { return }
        loadingOlder = true
        loadFailed = false
        defer { loadingOlder = false }
        do {
            if let page = try await api.overview(sessionID: sessionID, before: before) {
                history.append(contentsOf: page.messages)
            }
        } catch {
            loadFailed = true
        }
    }
}

private struct SwarmScreenshotView: View {
    @Environment(ConnectionStore.self) private var connection
    let sessionID: String
    let sequence: Int
    let index: Int
    let path: String
    @State private var image: UIImage?
    @State private var failed = false

    private var name: String { path.split(separator: "/").last.map(String.init) ?? path }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 220)
                    .clipShape(.rect(cornerRadius: 8))
                    .accessibilityLabel(name)
            } else if failed {
                Label("\(name) unavailable", systemImage: "photo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().accessibilityLabel("Loading \(name)")
            }
        }
        .task {
            guard image == nil, !failed, let api = connection.repository?.swarmAPI else { return }
            do {
                let data = try await api.screenshot(sessionID: sessionID, sequence: sequence, index: index)
                try Task.checkCancellation()
                image = UIImage(data: data)
                failed = image == nil
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
