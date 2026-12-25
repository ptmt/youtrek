import Foundation
import SwiftUI

@MainActor
final class YouTrekMobileBootstrap: ObservableObject {
    private enum Constants {
        static let issueQuery = IssueQuery(
            rawQuery: "#Unresolved sort by: updated desc",
            search: "",
            filters: [],
            sort: nil,
            page: IssueQuery.Page(size: 50, offset: 0)
        )
        static let boardIssuePage = IssueQuery.Page(size: 50, offset: 0)
    }

    @Published private(set) var accounts = TodoAccounts()
    @Published private(set) var issues: [IssueSummary] = []
    @Published private(set) var boards: [IssueBoard] = []
    @Published private(set) var projects: [IssueProject] = []
    @Published private(set) var storedAccount: StoredAccount?
    @Published private(set) var accountName: String?
    @Published private(set) var canSignIn: Bool = false
    @Published private(set) var isSignedIn: Bool = false
    @Published private(set) var isLoadingCache: Bool = false
    @Published private(set) var isAuthenticating: Bool = false
    @Published private(set) var isSyncing: Bool = false
    @Published private(set) var isLoadingProjects: Bool = false
    @Published private(set) var isSubmittingIssue: Bool = false
    @Published private(set) var lastRefreshAt: Date?
    @Published var errorMessage: String?

    private let configurationStore: AppConfigurationStore
    private let networkMonitor: NetworkRequestMonitor
    private let oauthConfiguration: YouTrackOAuthConfiguration?
    private let oauthRepository: AppAuthRepository?
    private var configuredAccountID: UUID?
    private var projectsLoadedForAccountID: UUID?

    init(
        configurationStore: AppConfigurationStore = AppConfigurationStore(),
        networkMonitor: NetworkRequestMonitor? = nil
    ) {
        self.configurationStore = configurationStore
        self.networkMonitor = networkMonitor ?? NetworkRequestMonitor()
        self.oauthConfiguration = try? YouTrackOAuthConfiguration.load()
        if let oauthConfiguration {
            self.oauthRepository = AppAuthRepository(configuration: oauthConfiguration)
        } else {
            self.oauthRepository = nil
        }

        let activeAccountID = configurationStore.activeAccountID()
        self.configuredAccountID = activeAccountID
        reloadAccounts()
    }

    func refresh() async {
        guard let context = activeAPIContext(), !isSyncing, !isLoadingCache else { return }
        let boardStore = IssueBoardLocalStore(accountID: context.account.id)
        let issueStore = IssueLocalStore(accountID: context.account.id)
        isLoadingCache = true
        let cachedIssues = await issueStore.loadIssues(for: Constants.issueQuery)
        let cachedBoards = await boardStore.loadFavoriteBoards()
        isLoadingCache = false
        guard isCurrent(context) else { return }
        issues = cachedIssues
        boards = cachedBoards

        errorMessage = nil
        isSyncing = true
        defer { isSyncing = false }
        let syncedIssues = await syncIssues(using: context)
        guard isCurrent(context) else { return }
        let syncedBoards = await syncBoards(using: context, boardStore: boardStore)
        guard isCurrent(context) else { return }
        issues = syncedIssues
        boards = syncedBoards
        lastRefreshAt = Date()
    }

    func signIn() async {
        guard let oauthRepository, let oauthConfiguration else { return }

        errorMessage = nil
        isAuthenticating = true
        defer { isAuthenticating = false }

        do {
            try await oauthRepository.signIn()
            guard let currentAccount = oauthRepository.currentAccount else { throw AuthError.notSignedIn }
            _ = configurationStore.upsertAccount(
                baseURL: oauthConfiguration.apiBaseURL,
                authMethod: .oauth,
                displayName: currentAccount.displayName,
                login: nil,
                userID: currentAccount.id.uuidString,
                allowBaseURLOnlyMatch: true
            )
            reloadAccounts()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func connect(server: String, token: String, alias: String) async {
        errorMessage = nil
        let name = alias.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let secret = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: server.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              !secret.isEmpty, name.isEmpty || TodoAccount.isValidAlias(name) else {
            errorMessage = "Check your server URL, permanent token and short name."
            return
        }
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            let account = try await configurationStore.connectAccount(url: url, token: secret, activate: true)
            _ = TodoAccount.alias(for: account, defaults: .standard, preferred: name.isEmpty ? nil : name)
            reloadAccounts()
        } catch {
            errorMessage = validationErrorMessage(for: error)
        }
    }

    func activate(_ id: UUID) {
        guard configurationStore.activateAccount(id: id) else { return }
        reloadAccounts()
    }

    func signOut() async {
        errorMessage = nil

        do {
            if storedAccount?.authMethod == .token {
                try configurationStore.clearToken()
            } else {
                try await oauthRepository?.signOut()
            }
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        issues = []
        boards = []
        projects = []
        lastRefreshAt = nil
        projectsLoadedForAccountID = nil

        reloadAccounts()
    }

    func handleOpenURL(_ url: URL) {
        guard let oauthRepository, oauthRepository.resumeExternalUserAgentFlow(with: url) else {
            return
        }
    }

    func loadProjectsIfNeeded() async throws {
        guard let context = activeAPIContext() else {
            projects = []
            projectsLoadedForAccountID = nil
            return
        }
        guard projectsLoadedForAccountID != context.account.id else { return }
        guard !isLoadingProjects else { return }

        isLoadingProjects = true
        defer { isLoadingProjects = false }

        let repository = YouTrackProjectRepository(
            configuration: context.apiConfiguration,
            monitor: networkMonitor
        )
        let fetched = try await repository.fetchProjects().filter { !$0.isArchived }
        guard isCurrent(context) else { return }
        projects = fetched
        projectsLoadedForAccountID = context.account.id
    }

    func createIssue(title: String, description: String, projectIdentifier: String) async throws -> IssueSummary {
        guard let context = activeAPIContext() else {
            throw AuthError.notSignedIn
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProjectIdentifier = projectIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedProjectIdentifier.isEmpty else {
            throw YouTrackAPIError.http(statusCode: 400, body: "Missing required issue fields.")
        }

        isSubmittingIssue = true
        defer { isSubmittingIssue = false }

        let repository = YouTrackIssueRepository(
            configuration: context.apiConfiguration,
            monitor: networkMonitor
        )
        let created = try await repository.createIssue(
            draft: IssueDraft(
                title: trimmedTitle,
                description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                projectID: trimmedProjectIdentifier,
                module: nil,
                priority: .normal,
                assigneeID: nil
            )
        )

        guard isCurrent(context) else { return created }
        issues.removeAll { $0.id == created.id }
        issues.insert(created, at: 0)
        lastRefreshAt = Date()
        return created
    }

    func fetchBoardIssues(for board: IssueBoard) async throws -> [IssueSummary] {
        guard let context = activeAPIContext() else {
            throw AuthError.notSignedIn
        }

        let repository = YouTrackIssueRepository(
            configuration: context.apiConfiguration,
            monitor: networkMonitor
        )
        return try await repository.fetchIssues(query: boardIssueQuery(for: board))
    }

    private struct APIContext {
        let account: StoredAccount
        let apiConfiguration: YouTrackAPIConfiguration
    }

    private func isCurrent(_ context: APIContext) -> Bool {
        !Task.isCancelled && isSignedIn && storedAccount?.id == context.account.id
    }

    func reloadAccounts() {
        ensureStoredOAuthAccountIfNeeded()
        storedAccount = configurationStore.activeAccount()
        configureStoresIfNeeded(for: storedAccount?.id)
        canSignIn = oauthRepository != nil

        accounts = TodoAccounts(all: configurationStore.cachedAccounts().compactMap {
            TodoAccount.live($0, configuration: configurationStore, defaults: .standard)
        }, defaultID: storedAccount?.id)

        accountName = storedAccount?.displayTitle
        guard let storedAccount else {
            isSignedIn = false
            return
        }
        switch storedAccount.authMethod {
        case .oauth:
            isSignedIn = oauthRepository?.currentAccount?.id.uuidString == storedAccount.userID && storedAccount.userID != nil
        case .token:
            isSignedIn = configurationStore.loadToken(for: storedAccount.id) != nil
        }
    }

    private func ensureStoredOAuthAccountIfNeeded() {
        guard configurationStore.activeAccount() == nil,
              let oauthRepository,
              let oauthConfiguration,
              let oauthAccount = oauthRepository.currentAccount
        else {
            return
        }

        _ = configurationStore.upsertAccount(
            baseURL: oauthConfiguration.apiBaseURL,
            authMethod: .oauth,
            displayName: oauthAccount.displayName,
            login: nil,
            userID: oauthAccount.id.uuidString,
            allowBaseURLOnlyMatch: true
        )
    }

    private func configureStoresIfNeeded(for accountID: UUID?) {
        guard configuredAccountID != accountID else { return }
        errorMessage = nil
        configuredAccountID = accountID
        issues = []
        lastRefreshAt = nil
        boards = []
        projects = []
        projectsLoadedForAccountID = nil
    }

    private func syncIssues(using context: APIContext) async -> [IssueSummary] {
        let repository = YouTrackIssueRepository(
            configuration: context.apiConfiguration,
            monitor: networkMonitor
        )
        let issueStore = IssueLocalStore(accountID: context.account.id)
        let coordinator = SyncCoordinator(
            issueRepository: repository,
            localStore: issueStore
        )
        let result = await coordinator.refreshIssuesWithStatus(
            using: Constants.issueQuery,
            currentUserID: configurationStore.loadUserID(),
            currentUserLogin: configurationStore.loadUserLogin(),
            currentUserDisplayName: configurationStore.loadUserDisplayName()
        )
        return result.issues
    }

    private func syncBoards(using context: APIContext, boardStore: IssueBoardLocalStore) async -> [IssueBoard] {
        let repository = YouTrackIssueBoardRepository(
            configuration: context.apiConfiguration,
            monitor: networkMonitor
        )

        do {
            let remoteBoards = try await repository.fetchBoards()
            await boardStore.saveRemoteBoards(remoteBoards)
            return await boardStore.loadFavoriteBoards()
        } catch {
            if isCurrent(context), errorMessage == nil {
                errorMessage = error.localizedDescription
            }
            return await boardStore.loadFavoriteBoards()
        }
    }

    private func activeAPIContext() -> APIContext? {
        guard let account = configurationStore.activeAccount(),
              isSignedIn, account.id == storedAccount?.id,
              let apiConfiguration = TodoIssueLookup.apiConfiguration(for: account, configuration: configurationStore)
        else { return nil }
        return APIContext(account: account, apiConfiguration: apiConfiguration)
    }

    private func boardIssueQuery(for board: IssueBoard) -> IssueQuery {
        let sprintName = board.sprintName(for: board.defaultSprintFilter)
        return IssueQuery(
            rawQuery: IssueQuery.boardQuery(boardName: board.name, sprintName: sprintName),
            search: "",
            filters: [],
            sort: .updated(descending: true),
            page: Constants.boardIssuePage
        )
    }

    private func validationErrorMessage(for error: Error) -> String {
        if let apiError = error as? YouTrackAPIError {
            switch apiError {
            case .http(let statusCode, _):
                if statusCode == 401 || statusCode == 403 {
                    return "Token was rejected by YouTrack. Make sure it is a permanent token with access to this instance."
                }
            default:
                break
            }
            return apiError.localizedDescription
        }
        return "Token validation failed: \(error.localizedDescription)"
    }
}
