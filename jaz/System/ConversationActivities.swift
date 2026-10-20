import ActivityKit
import Foundation

nonisolated struct ConversationProgress: Equatable {
    var id: String
    var title: String
    var kind: String
    var status: String
    var detail: String
}

@MainActor
final class ConversationActivities {
    private var tokenTasks: [String: Task<Void, Never>] = [:]
    private var registeredClients: [String: APIClient] = [:]
    private var scope: String?

    func reconcile(_ conversations: [ConversationProgress], client: APIClient, installationID: String, environment: String, enabled: Bool) async {
        if let scope, scope != client.baseURL {
            await reset().value
        }
        guard !Task.isCancelled else {
            return
        }
        scope = client.baseURL
        guard enabled, ActivityAuthorizationInfo().areActivitiesEnabled else {
            await reset().value
            return
        }
        for activity in Activity<ConversationActivity>.activities where activity.attributes.mode == "work" && activity.attributes.installationID != installationID {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        let existing = Activity<ConversationActivity>.activities.filter {
            $0.attributes.mode == "work" && $0.attributes.installationID == installationID && $0.activityState == .active
        }
        let byID = Dictionary(conversations.map { ($0.id, $0) }, uniquingKeysWith: { _, next in next })
        for activity in existing {
            guard !Task.isCancelled, scope == client.baseURL else {
                return
            }
            guard let conversation = byID[activity.attributes.conversationID] else {
                continue
            }
            await update(activity, conversation: conversation)
            if conversation.status == "working" || conversation.status == "waiting" {
                watch(activity, client: client, environment: environment)
            }
        }
        for conversation in conversations where conversation.status == "working" || conversation.status == "waiting" {
            guard !Task.isCancelled, scope == client.baseURL else {
                return
            }
            guard !existing.contains(where: { $0.attributes.conversationID == conversation.id }) else {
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
                    content: ActivityContent(state: state(conversation), staleDate: nil),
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
        for task in tokenTasks.values {
            task.cancel()
        }
        tokenTasks.removeAll()
        let ending = Activity<ConversationActivity>.activities.filter { $0.attributes.mode == "work" }
        let clients = registeredClients
        registeredClients = [:]
        scope = nil
        return Task {
            for activity in ending {
                await activity.end(nil, dismissalPolicy: .immediate)
                try? await clients[activity.id]?.send("/v1/mobile/activities/\(activity.id)", method: "DELETE", body: Optional<String>.none)
            }
        }
    }

    private func state(_ conversation: ConversationProgress) -> ConversationActivity.ContentState {
        .init(status: conversation.status, detail: conversation.detail)
    }

    private func update(_ activity: Activity<ConversationActivity>, conversation: ConversationProgress) async {
        let content = ActivityContent(state: state(conversation), staleDate: nil)
        if conversation.status == "working" || conversation.status == "waiting" {
            return
        } else {
            tokenTasks.removeValue(forKey: activity.id)?.cancel()
            await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(60)))
            let client = registeredClients.removeValue(forKey: activity.id)
            try? await client?.send("/v1/mobile/activities/\(activity.id)", method: "DELETE", body: Optional<String>.none)
        }
    }

    private func watch(_ activity: Activity<ConversationActivity>, client: APIClient, environment: String) {
        guard tokenTasks[activity.id] == nil else {
            return
        }
        registeredClients[activity.id] = client
        tokenTasks[activity.id] = Task {
            struct Registration: Encodable {
                var token: String
                var environment: String
                var session_id: String
            }
            @MainActor func register(_ token: Data) async -> Bool {
                guard !Task.isCancelled, scope == client.baseURL else {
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
            if let token = activity.pushToken {
                _ = await register(token)
            }
            for await token in activity.pushTokenUpdates {
                if !(await register(token)) {
                    break
                }
            }
            tokenTasks[activity.id] = nil
        }
    }
}
