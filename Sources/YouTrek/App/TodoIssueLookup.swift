import Foundation

struct TodoIssueLookup: Sendable {
    typealias Search = @Sendable (String) async throws -> [IssuePreview]

    var search: Search? = nil
    var projects: @Sendable () async throws -> [IssueProject] = { throw YouTrackAPIError.missingAccessToken }
    var create: @Sendable (_ projectID: String, _ title: String) async throws -> IssuePreview = { _, _ in
        throw YouTrackAPIError.missingAccessToken
    }
    var cached: @Sendable ([String]) async -> [IssuePreview] = { _ in [] }
    let fetch: @Sendable (String) async -> IssuePreview?

    @MainActor
    static func live(account: StoredAccount, configuration: AppConfigurationStore) -> Self {
        let local = IssueLocalStore(accountID: account.id)
        let api = apiConfiguration(for: account, configuration: configuration)
        let repository = api.map { YouTrackIssueRepository(configuration: $0) }
        return Self(
            search: { query in
                guard let repository else { throw YouTrackAPIError.missingAccessToken }
                return try await repository.searchIssuePreviews(query)
            },
            projects: {
                guard let api else { throw YouTrackAPIError.missingAccessToken }
                return try await YouTrackProjectRepository(configuration: api).fetchProjects()
            },
            create: { projectID, title in
                guard let repository else { throw YouTrackAPIError.missingAccessToken }
                return try await repository.createIssuePreview(projectID: projectID, title: title)
            },
            cached: { await local.loadIssues(readableIDs: $0).map(IssuePreview.init(summary:)) },
            fetch: { try? await repository?.fetchIssuePreview(readableID: $0) }
        )
    }

    @MainActor
    private static func apiConfiguration(for account: StoredAccount, configuration: AppConfigurationStore) -> YouTrackAPIConfiguration? {
        guard let url = account.apiBaseURL.map(StoredAccount.apiEndpoint(for:)) else { return nil }
        let provider: YouTrackAPITokenProvider
        switch account.authMethod {
        case .token:
            provider = YouTrackAPITokenProvider { [id = account.id] in
                guard let token = configuration.loadToken(for: id) else { throw YouTrackAPIError.missingAccessToken }
                return token
            }
        case .oauth:
            guard let oauth = try? YouTrackOAuthConfiguration.load(), oauth.apiBaseURL == url else { return nil }
            let auth = AppAuthRepository(configuration: oauth)
            guard let user = auth.currentAccount, user.id.uuidString == account.userID else { return nil }
            provider = YouTrackAPITokenProvider { try await auth.currentAccessToken() }
        }
        return YouTrackAPIConfiguration(baseURL: url, tokenProvider: provider)
    }

    // Limit concurrent requests when a whole list is pasted. Publish each result as it arrives.
    func refresh(_ ids: Set<String>, receive: @MainActor @Sendable (String, IssuePreview?) -> Void) async {
        await withTaskGroup(of: (String, IssuePreview?).self) { group in
            var remaining = ids.makeIterator()
            func enqueue() {
                guard !Task.isCancelled, let id = remaining.next() else { return }
                group.addTask { (id, await fetch(id)) }
            }
            for _ in 0..<4 { enqueue() }
            for await (id, issue) in group {
                if Task.isCancelled { break }
                await receive(id, issue?.readableID == id ? issue : nil)
                enqueue()
            }
        }
    }
}
