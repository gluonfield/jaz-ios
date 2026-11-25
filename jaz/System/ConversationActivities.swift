import ActivityKit
import Foundation

nonisolated struct ConversationProgress: Equatable {
    var id: String
    var title: String
    var kind: String
    var status: String
    var completedAt: String?
}

@MainActor
final class ConversationActivities {
    private var previous: [String: ConversationProgress] = [:]
    private var installationID: String?
    private var expiry: Task<Void, Never>?
    private var endings: [String: Task<Void, Never>] = [:]

    init() {
        for activity in Activity<ConversationActivity>.activities where activity.attributes.mode == "work" {
            end(activity)
        }
    }

    func reconcile(_ conversations: [ConversationProgress], client: APIClient?, installationID: String, enabled: Bool) {
        let current = Dictionary(conversations.map { ($0.id, $0) }, uniquingKeysWith: { _, next in next })
        let before = self.installationID == installationID ? previous : [:]
        previous = current
        self.installationID = installationID

        for activity in Activity<ConversationActivity>.activities where activity.attributes.mode != "voice" {
            if !enabled || activity.attributes.mode == "work" || activity.attributes.installationID != installationID {
                end(activity, client: activity.attributes.mode == "work" && activity.attributes.installationID == installationID ? client : nil)
            }
        }
        guard enabled, ActivityAuthorizationInfo().areActivitiesEnabled else {
            return
        }
        let completions = current.values.filter { conversation in
            guard conversation.status == "finished",
                  let old = before[conversation.id],
                  let completedAt = conversation.completedAt,
                  completedAt != old.completedAt,
                  let date = ISODate.parse(completedAt),
                  date > (old.completedAt.flatMap(ISODate.parse) ?? .distantPast) else {
                return false
            }
            return (0...60).contains(Date().timeIntervalSince(date))
        }
        guard let completed = completions.max(by: {
            (ISODate.parse($0.completedAt ?? "") ?? .distantPast) < (ISODate.parse($1.completedAt ?? "") ?? .distantPast)
        }), !Activity<ConversationActivity>.activities.contains(where: { $0.attributes.mode == "voice" && $0.activityState == .active }) else {
            return
        }
        for activity in Activity<ConversationActivity>.activities where activity.attributes.mode == "completion" {
            end(activity)
        }
        let attributes = ConversationActivity(
            conversationID: completed.id, title: completed.title, kind: completed.kind,
            mode: "completion", installationID: installationID
        )
        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: .init(status: "finished", detail: "Finished"), staleDate: nil),
                pushType: nil,
                style: .transient
            )
            expiry?.cancel()
            expiry = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    return
                }
                self?.end(activity)
            }
        } catch {
            // Live Activities may be disabled or at the system limit.
        }
    }

    func reset() -> Task<Void, Never> {
        expiry?.cancel()
        expiry = nil
        previous = [:]
        installationID = nil
        for activity in Activity<ConversationActivity>.activities where activity.attributes.mode != "voice" {
            end(activity)
        }
        let pending = Array(endings.values)
        return Task {
            for task in pending {
                await task.value
            }
        }
    }

    private func end(_ activity: Activity<ConversationActivity>, client: APIClient? = nil) {
        guard endings[activity.id] == nil else {
            return
        }
        endings[activity.id] = Task {
            defer { endings[activity.id] = nil }
            await activity.end(nil, dismissalPolicy: .immediate)
            try? await client?.send("/v1/mobile/activities/\(activity.id)", method: "DELETE", body: Optional<String>.none)
        }
    }
}
