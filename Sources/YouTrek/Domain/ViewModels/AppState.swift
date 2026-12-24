import Foundation
import Combine

@MainActor
final class AppState: ObservableObject {
    @Published var selectedSidebarItem: SidebarItem?
    @Published private(set) var sidebarSections: [SidebarSection] = []
    @Published var selectedIssue: IssueSummary?
    @Published var selectedIssueIDs: Set<IssueSummary.ID> = []
    @Published private(set) var issues: [IssueSummary]
    @Published private(set) var draftRecords: [IssueDraftRecord] = []
    @Published var selectedDraftID: UUID?
    @Published private(set) var issueSeenUpdates: [IssueSummary.ID: Date] = [:]
    @Published private(set) var issueDetails: [IssueSummary.ID: IssueDetail] = [:]
    @Published private(set) var issueDetailLoadingIDs: Set<IssueSummary.ID> = []
    @Published private(set) var inboxFieldUsage: [String: [String: Int]] = [:]
    @Published private(set) var isSyncing: Bool = false
    @Published private(set) var syncStatusMessage: String? = nil
    @Published var latestNotice: OperationNotice?
    @Published private(set) var isLoadingIssues: Bool = false
    @Published private(set) var hasCompletedIssueSync: Bool = false
    @Published private(set) var hasCompletedBoardSync: Bool = false
    @Published private(set) var hasCompletedSavedSearchSync: Bool = false
    @Published private(set) var currentUserDisplayName: String? = nil
    @Published private(set) var currentUserLogin: String? = nil
    @Published private(set) var currentUserID: String? = nil
    @Published private(set) var boardSyncTimestamps: [String: Date] = [:]
    @Published private(set) var boardDataSourceEvents: [String: [BoardDataSourceEvent]] = [:]
    @Published private(set) var issueListDataSourceEvents: [String: [IssueListDataSourceEvent]] = [:]
    @Published private var boardSprintFilters: [String: BoardSprintFilter] = [:]
    @Published var activeConflict: ConflictNotice?
    @Published var subIssueRefresh: SubIssueRefresh?
    @Published var issueDetailRefresh: IssueDetailRefresh?
    private let boardDataSourceEventLimit = 60
    private let issueListDataSourceEventLimit = 60

    init(issues: [IssueSummary] = []) {
        self.issues = issues
    }

    func replaceIssues(with newIssues: [IssueSummary]) {
        guard issues != newIssues else { return }
        issues = newIssues
        if selectedIssue?.isDraft == true {
            return
        }

        // Keep the user's selection stable across list refreshes (e.g. a remote
        // sync landing after the cached load); only fall back to the first row
        // when the previous selection is no longer in the list.
        let newIDs = Set(newIssues.map(\.id))
        if let current = selectedIssue, newIDs.contains(current.id) {
            if let updated = newIssues.first(where: { $0.id == current.id }), updated != current {
                selectedIssue = updated
            }
            let retained = selectedIssueIDs.intersection(newIDs)
            let resolved = retained.isEmpty ? [current.id] : retained
            if selectedIssueIDs != resolved {
                selectedIssueIDs = resolved
            }
            return
        }
        if selectedIssue == nil, !selectedIssueIDs.isEmpty {
            let retained = selectedIssueIDs.intersection(newIDs)
            if !retained.isEmpty {
                if selectedIssueIDs != retained {
                    selectedIssueIDs = retained
                }
                return
            }
        }

        if let first = newIssues.first {
            selectedIssue = first
            selectedIssueIDs = [first.id]
        } else {
            selectedIssueIDs.removeAll()
        }
    }

    func setDrafts(_ drafts: [IssueDraftRecord]) {
        draftRecords = drafts.sorted { $0.updatedAt > $1.updatedAt }
    }

    func addDraft(_ record: IssueDraftRecord) {
        draftRecords.append(record)
        draftRecords.sort { $0.updatedAt > $1.updatedAt }
    }

    func updateDraft(_ record: IssueDraftRecord) {
        if let index = draftRecords.firstIndex(where: { $0.id == record.id }) {
            draftRecords[index] = record
        } else {
            draftRecords.append(record)
        }
        draftRecords.sort { $0.updatedAt > $1.updatedAt }
    }

    func removeDraft(id: UUID) {
        draftRecords.removeAll { $0.id == id }
        if selectedDraftID == id {
            selectedDraftID = nil
        }
        selectedIssueIDs.remove(id)
        if selectedIssue?.draftID == id {
            selectedIssue = nil
        }
    }

    func draftRecord(id: UUID) -> IssueDraftRecord? {
        draftRecords.first(where: { $0.id == id })
    }

    func updateIssue(_ issue: IssueSummary) {
        if let index = issues.firstIndex(where: { $0.id == issue.id }) {
            issues[index] = issue
        } else {
            issues.append(issue)
        }
        if selectedIssue?.id == issue.id {
            selectedIssue = issue
        }
    }

    func updateIssueSeenUpdates(_ updates: [IssueSummary.ID: Date]) {
        guard !updates.isEmpty else { return }
        let merged = issueSeenUpdates.merging(updates) { _, new in new }
        // Avoid publishing (and re-rendering every observer) when nothing changed.
        guard merged != issueSeenUpdates else { return }
        issueSeenUpdates = merged
    }

    func markIssueSeen(_ issue: IssueSummary) {
        guard issueSeenUpdates[issue.id] != issue.updatedAt else { return }
        issueSeenUpdates[issue.id] = issue.updatedAt
    }

    func markIssuesSeen(_ issues: [IssueSummary]) {
        guard !issues.isEmpty else { return }
        var updates: [IssueSummary.ID: Date] = [:]
        for issue in issues {
            updates[issue.id] = issue.updatedAt
        }
        updateIssueSeenUpdates(updates)
    }

    func resetIssueSeenUpdates() {
        issueSeenUpdates = [:]
    }

    func issueDetail(for issue: IssueSummary) -> IssueDetail? {
        issueDetails[issue.id]
    }

    func isIssueDetailLoading(_ id: IssueSummary.ID) -> Bool {
        issueDetailLoadingIDs.contains(id)
    }

    func updateIssueDetail(_ detail: IssueDetail) {
        issueDetails[detail.id] = detail
    }

    func recordComment(_ comment: IssueComment, for issue: IssueSummary) {
        if let detail = issueDetails[issue.id] {
            issueDetails[issue.id] = detail.appending(comment: comment)
        }
        let updatedAt = max(issue.updatedAt, comment.createdAt)
        updateIssue(issue.updating(updatedAt: updatedAt))
    }

    func appendAttachments(_ attachments: [IssueAttachment], to issueID: IssueSummary.ID) {
        guard !attachments.isEmpty, let detail = issueDetails[issueID] else { return }
        issueDetails[issueID] = detail.appending(attachments: attachments)
    }

    func setIssueDetailLoading(_ id: IssueSummary.ID, isLoading: Bool) {
        if isLoading {
            issueDetailLoadingIDs.insert(id)
        } else {
            issueDetailLoadingIDs.remove(id)
        }
    }

    func resetIssueDetails() {
        issueDetails = [:]
        issueDetailLoadingIDs = []
    }

    func updateInboxFieldUsage(from issues: [IssueSummary]) {
        inboxFieldUsage = Self.buildInboxFieldUsage(from: issues)
    }

    func inboxFieldUsageScore(for fieldName: String) -> Int {
        let normalized = Self.normalizedFieldName(fieldName)
        guard let values = inboxFieldUsage[normalized] else { return 0 }
        return values.values.reduce(0, +)
    }

    func inboxFieldUsageCounts(for fieldName: String) -> [String: Int] {
        let normalized = Self.normalizedFieldName(fieldName)
        return inboxFieldUsage[normalized] ?? [:]
    }

    func isIssueUnread(_ issue: IssueSummary) -> Bool {
        guard let seenAt = issueSeenUpdates[issue.id] else { return true }
        return issue.updatedAt > seenAt
    }

    func updateSidebar(
        sections: [SidebarSection],
        preferredSelectionID: SidebarItem.ID?,
        fallbackToFirstItem: Bool = true
    ) {
        // Sidebar data refreshes on every sync cycle; republishing unchanged
        // sections or selection cascades into selection handlers and pane
        // re-renders, so only publish real changes. SidebarItem's == is
        // id-only, so compare content explicitly.
        let sectionsChanged = sidebarSections.count != sections.count
            || !zip(sidebarSections, sections).allSatisfy { $0.hasSameContent(as: $1) }
        if sectionsChanged {
            sidebarSections = sections
        }
        let items = sections.flatMap(\.items)

        if let current = selectedSidebarItem,
           let updated = items.first(where: { $0.id == current.id }) {
            if !current.hasSameContent(as: updated) {
                selectedSidebarItem = updated
            }
            return
        }

        if let preferredSelectionID,
           let preferred = items.first(where: { $0.id == preferredSelectionID }) {
            if selectedSidebarItem != preferred {
                selectedSidebarItem = preferred
            }
        } else if fallbackToFirstItem {
            if selectedSidebarItem != items.first {
                selectedSidebarItem = items.first
            }
        } else if selectedSidebarItem != nil {
            selectedSidebarItem = nil
        }
    }

    func filteredIssues(_ issues: [IssueSummary], searchQuery: String) -> [IssueSummary] {
        let parsed = parseSearchQuery(searchQuery)
        var filtered = issues
        if !parsed.statusFilters.isEmpty {
            let statusKeys = Set(parsed.statusFilters.map(Self.normalizedStatusKey))
            filtered = filtered.filter { issue in
                let displayKey = Self.normalizedStatusKey(issue.status.displayName)
                let rawKey = Self.normalizedStatusKey(issue.status.rawValue)
                return statusKeys.contains(displayKey) || statusKeys.contains(rawKey)
            }
        }

        let trimmed = parsed.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return filtered }
        let lowercased = trimmed.lowercased()
        return filtered.filter { issue in
            issue.title.lowercased().contains(lowercased) ||
            issue.readableID.lowercased().contains(lowercased) ||
            issue.projectName.lowercased().contains(lowercased)
        }
    }

    func filteredIssues(searchQuery: String) -> [IssueSummary] {
        filteredIssues(issues, searchQuery: searchQuery)
    }

    func publishNotice(_ message: String, issueToOpen: IssueSummary? = nil) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        latestNotice = OperationNotice(message: trimmed, issueToOpen: issueToOpen)
    }

    func clearNotice() {
        latestNotice = nil
    }

    private func parseSearchQuery(_ query: String) -> (text: String, statusFilters: [String]) {
        let pattern = #"(?i)\b(status|state)\s*:\s*(\"([^\"]+)\"|'([^']+)'|([^\s]+))"#
        let regex = try? NSRegularExpression(pattern: pattern)
        guard let regex else {
            return (query, [])
        }

        let range = NSRange(query.startIndex..., in: query)
        let matches = regex.matches(in: query, range: range)
        var filters: [String] = []
        for match in matches {
            let captureRanges = [3, 4, 5]
            for index in captureRanges {
                let captureRange = match.range(at: index)
                if captureRange.location != NSNotFound,
                   let range = Range(captureRange, in: query) {
                    let raw = query[range]
                    let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    filters.append(contentsOf: parts.filter { !$0.isEmpty })
                    break
                }
            }
        }

        let stripped = regex.stringByReplacingMatches(in: query, range: range, withTemplate: "")
        return (stripped, filters)
    }

    private static func normalizedStatusKey(_ value: String) -> String {
        let scalars = value.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars)).lowercased()
    }

    func updateSyncActivity(isSyncing: Bool, label: String?) {
        // The sync queue reports per-operation; avoid republishing when the
        // values are unchanged so observers aren't invalidated per operation.
        if self.isSyncing != isSyncing {
            self.isSyncing = isSyncing
        }
        if self.syncStatusMessage != label {
            self.syncStatusMessage = label
        }
    }

    func recordIssueSyncCompleted() {
        hasCompletedIssueSync = true
    }

    func recordBoardListSyncCompleted() {
        hasCompletedBoardSync = true
    }

    func recordSavedSearchSyncCompleted() {
        hasCompletedSavedSearchSync = true
    }

    func recordSubIssueLink(parentReadableID: String) {
        let trimmed = parentReadableID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        subIssueRefresh = SubIssueRefresh(parentReadableID: trimmed)
    }

    func recordIssueDetailRefresh(readableID: String) {
        let trimmed = readableID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        issueDetailRefresh = IssueDetailRefresh(readableID: trimmed)
    }

    func prefillInitialSyncState(issues: Bool, boards: Bool, savedSearches: Bool) {
        hasCompletedIssueSync = issues
        hasCompletedBoardSync = boards
        hasCompletedSavedSearchSync = savedSearches
    }

    func resetBoardSyncState() {
        boardSyncTimestamps = [:]
        boardSprintFilters = [:]
        boardDataSourceEvents = [:]
        issueListDataSourceEvents = [:]
    }

    func resetInitialSyncState() {
        hasCompletedIssueSync = false
        hasCompletedBoardSync = false
        hasCompletedSavedSearchSync = false
    }

    func setCurrentUserDisplayName(_ name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        currentUserDisplayName = trimmed?.isEmpty == false ? trimmed : nil
    }

    func setCurrentUserProfile(displayName: String?, login: String?, id: String?) {
        let trimmedName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLogin = login?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedID = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        currentUserDisplayName = trimmedName?.isEmpty == false ? trimmedName : nil
        currentUserLogin = trimmedLogin?.isEmpty == false ? trimmedLogin : nil
        currentUserID = trimmedID?.isEmpty == false ? trimmedID : nil
    }

    var hasCompletedInitialSync: Bool {
        hasCompletedIssueSync && hasCompletedBoardSync && hasCompletedSavedSearchSync
    }

    var initialSyncProgress: Double {
        let total: Double = 3
        let completed: Double = (hasCompletedIssueSync ? 1 : 0)
            + (hasCompletedBoardSync ? 1 : 0)
            + (hasCompletedSavedSearchSync ? 1 : 0)
        return completed / total
    }

    func recordBoardSync(boardID: String, at date: Date = Date()) {
        boardSyncTimestamps[boardID] = date
    }

    func recordBoardDataSourceEvent(boardID: String, message: String, at date: Date = Date()) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var events = boardDataSourceEvents[boardID, default: []]
        events.append(BoardDataSourceEvent(timestamp: date, message: trimmed))
        if events.count > boardDataSourceEventLimit {
            events.removeFirst(events.count - boardDataSourceEventLimit)
        }
        boardDataSourceEvents[boardID] = events
    }

    func boardDataSourceEvents(for boardID: String) -> [BoardDataSourceEvent] {
        boardDataSourceEvents[boardID] ?? []
    }

    func recordIssueListDataSourceEvent(listID: String, message: String, at date: Date = Date()) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var events = issueListDataSourceEvents[listID, default: []]
        events.append(IssueListDataSourceEvent(timestamp: date, message: trimmed))
        if events.count > issueListDataSourceEventLimit {
            events.removeFirst(events.count - issueListDataSourceEventLimit)
        }
        issueListDataSourceEvents[listID] = events
    }

    func issueListDataSourceEvents(for listID: String) -> [IssueListDataSourceEvent] {
        issueListDataSourceEvents[listID] ?? []
    }

    func sprintFilter(for board: IssueBoard) -> BoardSprintFilter {
        if let existing = boardSprintFilters[board.id] {
            return board.resolveSprintFilter(existing)
        }

        return board.defaultSprintFilter
    }

    func updateSprintFilter(_ filter: BoardSprintFilter, for boardID: String) {
        boardSprintFilters[boardID] = filter
    }

    func boardSyncStatus(for item: SidebarItem, now: Date = Date()) -> String? {
        guard let boardID = item.boardID else { return nil }
        return boardSyncStatus(boardID: boardID, now: now)
    }

    func boardSyncStatus(boardID: String, now: Date = Date()) -> String {
        guard let date = boardSyncTimestamps[boardID] else { return "never" }
        return relativeTimeString(since: date, now: now)
    }

    func setIssuesLoading(_ isLoading: Bool) {
        guard isLoadingIssues != isLoading else { return }
        isLoadingIssues = isLoading
    }

    func presentConflict(_ conflict: ConflictNotice) {
        activeConflict = conflict
    }
}

struct OperationNotice: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let issueToOpen: IssueSummary?
}

struct SubIssueRefresh: Identifiable, Equatable {
    let id = UUID()
    let parentReadableID: String
}

struct IssueDetailRefresh: Identifiable, Equatable {
    let id = UUID()
    let readableID: String
}

private extension AppState {
    static func normalizedFieldName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func buildInboxFieldUsage(from issues: [IssueSummary]) -> [String: [String: Int]] {
        let excludedKeys: Set<String> = ["assignee", "state", "status", "priority"]
        let recent = issues.sorted { $0.updatedAt > $1.updatedAt }.prefix(50)
        var usage: [String: [String: Int]] = [:]
        for issue in recent {
            for (key, values) in issue.customFieldValues {
                let normalizedKey = normalizedFieldName(key)
                guard !normalizedKey.isEmpty, !excludedKeys.contains(normalizedKey) else { continue }
                for value in values {
                    let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedValue.isEmpty else { continue }
                    usage[normalizedKey, default: [:]][trimmedValue, default: 0] += 1
                }
            }
        }
        return usage
    }

    func relativeTimeString(since date: Date, now: Date) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        if elapsed < 60 {
            return "just now"
        }
        let minutes = elapsed / 60
        if minutes < 60 {
            return "\(minutes) min ago"
        }
        let hours = minutes / 60
        if hours < 24 {
            return "\(hours) hr ago"
        }
        let days = hours / 24
        return "\(days) d ago"
    }
}

struct BoardDataSourceEvent: Identifiable, Hashable, Sendable {
    let id: UUID
    let timestamp: Date
    let message: String

    init(id: UUID = UUID(), timestamp: Date, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.message = message
    }
}

struct IssueListDataSourceEvent: Identifiable, Hashable, Sendable {
    let id: UUID
    let timestamp: Date
    let message: String

    init(id: UUID = UUID(), timestamp: Date, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.message = message
    }
}

enum AppStatePlaceholder {
    static func sampleIssues() -> [IssueSummary] {
        let people = [
            Person(displayName: "Taylor Atkins"),
            Person(displayName: "Morgan Chan"),
            Person(displayName: "Ola Svensson"),
            Person(displayName: "Priya Desai")
        ]

        return [
            IssueSummary(
                readableID: "YT-101",
                title: "Set up Apollo + SQLite normalized cache",
                projectName: "YouTrek",
                updatedAt: Date().addingTimeInterval(-3600),
                assignee: people[0],
                reporter: people[1],
                priority: .high,
                status: .inProgress,
                tags: ["sync", "networking"]
            ),
            IssueSummary(
                readableID: "YT-96",
                title: "Implement OAuth login via AppAuth",
                projectName: "YouTrek",
                updatedAt: Date().addingTimeInterval(-7200),
                assignee: people[1],
                reporter: people[2],
                priority: .critical,
                status: .blocked,
                tags: ["auth"]
            ),
            IssueSummary(
                readableID: "YT-87",
                title: "Design command palette commands",
                projectName: "YouTrek",
                updatedAt: Date().addingTimeInterval(-10800),
                assignee: people[2],
                reporter: people[3],
                priority: .normal,
                status: .inReview,
                tags: ["ux"]
            ),
            IssueSummary(
                readableID: "YT-75",
                title: "Persist split view column widths",
                projectName: "YouTrek",
                updatedAt: Date().addingTimeInterval(-86400),
                assignee: people[3],
                reporter: people[0],
                priority: .low,
                status: .done,
                tags: ["macOS", "polish"]
            )
        ]
    }
}

struct WorkspaceIssueListComposer {
    static func selectionShowsDrafts(_ selection: SidebarItem) -> Bool {
        selection.isInbox || selection.title.caseInsensitiveCompare("Inbox") == .orderedSame
    }

    @MainActor
    static func visibleIssues(appState: AppState, selection: SidebarItem?, searchQuery: String) -> [IssueSummary] {
        let baseIssues: [IssueSummary]
        if let selection, selectionShowsDrafts(selection) {
            let drafts = appState.draftRecords
                .sorted { $0.updatedAt > $1.updatedAt }
                .map { IssueSummary.draft($0) }
            baseIssues = drafts + appState.issues
        } else {
            baseIssues = appState.issues
        }
        return appState.filteredIssues(baseIssues, searchQuery: searchQuery)
    }
}
