import Foundation

extension CloudSessionRepository {
    // MARK: - Cloud Environments, Connected Machines & GitHub Repositories

    func listEnvironments(spaceID: String? = nil) async throws -> [CloudEnvironment] {
        var queryItems: [URLQueryItem] = []
        if let spaceID = spaceID?.trimmed.nilIfEmpty {
            queryItems.append(URLQueryItem(name: "space_id", value: spaceID))
        }
        let path = queryItems.isEmpty
            ? "/v1/environments"
            : Self.queryPath("/v1/environments", queryItems: queryItems)
        do {
            let response: CloudEnvironmentsResponse = try await client.get(path)
            return response.environments ?? []
        } catch let error as APIError where Self.isMissingRoute(error) {
            return []
        }
    }

    func listMachines() async throws -> [CloudMachine] {
        do {
            let response: CloudMachinesResponse = try await client.get("/v1/machines")
            return response.machines ?? []
        } catch let error as APIError where Self.isMissingRoute(error) {
            return []
        }
    }

    func listGitHubRepos(query: String? = nil, includePersonal: Bool = true) async throws -> CloudGitHubReposResult {
        var queryItems: [URLQueryItem] = []
        if let query = query?.trimmed.nilIfEmpty {
            queryItems.append(URLQueryItem(name: "q", value: query))
        }
        if !includePersonal {
            queryItems.append(URLQueryItem(name: "include_personal", value: "false"))
        }
        let path = queryItems.isEmpty
            ? "/v1/github/repos"
            : Self.queryPath("/v1/github/repos", queryItems: queryItems)
        do {
            let response: CloudGitHubReposResponse = try await client.get(path)
            let repos = response.repos ?? []
            let linked = response.userLinked ?? !repos.isEmpty
            let connectRequired = response.connectRequired ?? !linked
            return CloudGitHubReposResult(
                repos: repos,
                userLinked: linked,
                connectRequired: connectRequired,
                connectLink: response.connectLink,
                notice: response.error?.trimmed.nilIfEmpty
            )
        } catch let APIError.http(status, message) where status == 428 {
            return CloudGitHubReposResult(
                repos: [],
                userLinked: false,
                connectRequired: true,
                connectLink: "jaz://plugin/github/connect",
                notice: message.trimmed.nilIfEmpty ?? "Connect your GitHub account in Plugins to browse repositories."
            )
        } catch let error as APIError where Self.isMissingRoute(error) {
            return .empty
        }
    }
}
