import ActivityKit
import Foundation

nonisolated struct ConversationProgress: Equatable {
    var id: String
    var title: String
    var kind: String
    var status: String
    var detail: String

    var isOngoing: Bool {
        status == "working" || status == "waiting"
    }
}

@MainActor
final class ConversationActivities {
    private struct Registration {
        var activity: Activity<ConversationActivity>
        var client: APIClient
        var task: Task<Void, Never>?
    }

    private var registrations: [String: Registration] = [:]
    private var endings: [String: Task<Void, Never>] = [:]

    func reconcile(_ conversations: [ConversationProgress], client: APIClient, installationID: String, environment: String, enabled: Bool) {
        guard enabled, ActivityAuthorizationInfo().areActivitiesEnabled else {
            _ = reset()
            return
        }
        for registration in Array(registrations.values) where registration.activity.activityState == .ended || registration.activity.activityState == .dismissed {
            end(registration.activity)
        }
        for activity in Activity<ConversationActivity>.activities where activity.attributes.mode == "work" && activity.attributes.installationID != installationID {
            end(activity)
        }
        let existing = Activity<ConversationActivity>.activities.filter {
            $0.attributes.mode == "work" && $0.attributes.installationID == installationID && endings[$0.id] == nil && ($0.activityState == .active || $0.activityState == .stale)
        }
        let byID = Dictionary(conversations.map { ($0.id, $0) }, uniquingKeysWith: { _, next in next })
        for conversation in byID.values {
            let matches = existing.filter { $0.attributes.conversationID == conversation.id }
            for duplicate in matches.dropFirst() {
                end(duplicate)
            }
            guard conversation.isOngoing else {
                if let activity = matches.first {
                    end(activity, content: ActivityContent(state: state(conversation), staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(60)))
                }
                continue
            }
            if let activity = matches.first {
                watch(activity, client: client, environment: environment)
                continue
            }
            do {
                let attributes = ConversationActivity(
                    conversationID: conversation.id,
                    title: conversation.title,
                    kind: conversation.kind,
                    mode: "work",
                    installationID: installationID
                )
                let activity = try Activity.request(
                    attributes: attributes,
                    content: ActivityContent(state: state(conversation), staleDate: Date().addingTimeInterval(180)),
                    pushType: .token
                )
                watch(activity, client: client, environment: environment)
            } catch {
                // Live Activities may be disabled or at the system limit.
                continue
            }
        }
    }

    func reset() -> Task<Void, Never> {
        let tracked = registrations.values.map(\.activity)
        let untracked = Activity<ConversationActivity>.activities.filter {
            $0.attributes.mode == "work" && registrations[$0.id] == nil
        }
        for activity in tracked + untracked {
            end(activity)
        }
        let pending = Array(endings.values)
        return Task {
            for task in pending {
                await task.value
            }
        }
    }

    private func state(_ conversation: ConversationProgress) -> ConversationActivity.ContentState {
        .init(status: conversation.status, detail: conversation.detail)
    }

    private func end(_ activity: Activity<ConversationActivity>, content: ActivityContent<ConversationActivity.ContentState>? = nil, dismissalPolicy: ActivityUIDismissalPolicy = .immediate) {
        guard endings[activity.id] == nil else {
            return
        }
        let registration = registrations.removeValue(forKey: activity.id)
        registration?.task?.cancel()
        endings[activity.id] = Task {
            defer { endings[activity.id] = nil }
            await activity.end(content, dismissalPolicy: dismissalPolicy)
            try? await registration?.client.send("/v1/mobile/activities/\(activity.id)", method: "DELETE", body: Optional<String>.none)
        }
    }

    private func watch(_ activity: Activity<ConversationActivity>, client: APIClient, environment: String) {
        guard registrations[activity.id]?.task == nil else {
            return
        }
        let task = Task { [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.registrations[activity.id]?.task = nil
                }
            }
            struct Registration: Encodable {
                var token: String
                var environment: String
                var session_id: String
            }
            @MainActor func register(_ token: Data) async -> Bool {
                guard !Task.isCancelled else {
                    return false
                }
                let registration = Registration(
                    token: token.map { String(format: "%02x", $0) }.joined(),
                    environment: environment,
                    session_id: activity.attributes.conversationID
                )
                do {
                    for attempt in 0..<3 {
                        do {
                            try await client.send("/v1/mobile/activities/\(activity.id)", method: "PUT", body: registration)
                            return true
                        } catch {
                            guard !Task.isCancelled, attempt < 2 else {
                                return false
                            }
                            try await Task.sleep(for: .seconds(2))
                        }
                    }
                } catch {
                    return false
                }
                return false
            }
            if let token = activity.pushToken, !(await register(token)) {
                return
            }
            for await token in activity.pushTokenUpdates {
                if !(await register(token)) {
                    break
                }
            }
        }
        registrations[activity.id] = Registration(activity: activity, client: client, task: task)
    }
}
