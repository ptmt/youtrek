import Foundation

/// The literal workflow label can be more specific than the normalized IssueStatus.
struct IssuePreview: Equatable, Sendable {
    let readableID: String
    let title: String
    let status: String
}

extension IssuePreview {
    init(summary: IssueSummary) {
        self.init(readableID: summary.readableID, title: summary.title,
                  status: summary.fieldValues(named: "State").first
                    ?? summary.fieldValues(named: "Status").first ?? summary.status.displayName)
    }
}

struct IssueSummary: Identifiable, Hashable, Sendable, Codable {
    let id: UUID
    let readableID: String
    let title: String
    let projectName: String
    let updatedAt: Date
    let updatedBy: Person?
    let assignee: Person?
    let reporter: Person?
    let priority: IssuePriority
    let status: IssueStatus
    let tags: [String]
    let customFieldValues: [String: [String]]
    let draftID: UUID?

    init(
        id: UUID = UUID(),
        readableID: String,
        title: String,
        projectName: String,
        updatedAt: Date = .now,
        updatedBy: Person? = nil,
        assignee: Person? = nil,
        reporter: Person? = nil,
        priority: IssuePriority = .normal,
        status: IssueStatus = .open,
        tags: [String] = [],
        customFieldValues: [String: [String]] = [:],
        draftID: UUID? = nil
    ) {
        self.id = id
        self.readableID = readableID
        self.title = title
        self.projectName = projectName
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
        self.assignee = assignee
        self.reporter = reporter
        self.priority = priority
        self.status = status
        self.tags = tags
        self.customFieldValues = customFieldValues
        self.draftID = draftID
    }

    var assigneeDisplayName: String {
        assignee?.displayName ?? "Unassigned"
    }

    var reporterDisplayName: String {
        reporter?.displayName ?? "Unknown"
    }

    func fieldValues(named fieldName: String) -> [String] {
        let key = fieldName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return customFieldValues[key] ?? []
    }
}

extension IssueSummary {
    func updating(updatedAt date: Date) -> IssueSummary {
        IssueSummary(
            id: id,
            readableID: readableID,
            title: title,
            projectName: projectName,
            updatedAt: date,
            updatedBy: updatedBy,
            assignee: assignee,
            reporter: reporter,
            priority: priority,
            status: status,
            tags: tags,
            customFieldValues: customFieldValues,
            draftID: draftID
        )
    }
}

extension IssueSummary {
    var isDraft: Bool { draftID != nil }

    static func draft(_ record: IssueDraftRecord) -> IssueSummary {
        let trimmedTitle = record.draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedTitle.isEmpty ? "Untitled Draft" : trimmedTitle
        let trimmedProject = record.draft.projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectName = trimmedProject.isEmpty ? "No Project" : trimmedProject
        let statusLabel = record.status == .failed ? "Draft Failed" : "Draft"
        return IssueSummary(
            id: record.id,
            readableID: "Draft",
            title: title,
            projectName: projectName,
            updatedAt: record.updatedAt,
            updatedBy: nil,
            assignee: nil,
            reporter: nil,
            priority: record.draft.priority,
            status: .custom(statusLabel),
            tags: [],
            customFieldValues: [:],
            draftID: record.id
        )
    }
}

struct Person: Identifiable, Hashable, Sendable, Codable {
    let id: UUID
    let displayName: String
    let avatarURL: URL?
    let login: String?
    let remoteID: String?

    init(
        id: UUID = UUID(),
        displayName: String,
        avatarURL: URL? = nil,
        login: String? = nil,
        remoteID: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.avatarURL = avatarURL
        self.login = login
        self.remoteID = remoteID
    }
}

extension Person {
    static func stableID(for source: String) -> UUID {
        var hashBytes = [UInt8](repeating: 0, count: 16)
        let data = Array(source.utf8)
        for (index, byte) in data.enumerated() {
            hashBytes[index % 16] = hashBytes[index % 16] &+ byte &+ UInt8(index % 7)
        }
        return UUID(uuid: (
            hashBytes[0], hashBytes[1], hashBytes[2], hashBytes[3],
            hashBytes[4], hashBytes[5], hashBytes[6], hashBytes[7],
            hashBytes[8], hashBytes[9], hashBytes[10], hashBytes[11],
            hashBytes[12], hashBytes[13], hashBytes[14], hashBytes[15]
        ))
    }

    var issueFieldOption: IssueFieldOption? {
        let trimmedID = remoteID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedID = trimmedID.isEmpty ? "" : trimmedID
        let name = login ?? displayName
        let identifier = resolvedID.isEmpty ? name : resolvedID
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return IssueFieldOption(
            id: resolvedID,
            name: name,
            displayName: displayName,
            login: login,
            avatarURL: avatarURL,
            ordinal: nil
        )
    }

    static func from(option: IssueFieldOption) -> Person {
        let seedParts = [option.id, option.login ?? "", option.displayName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let seed = seedParts.isEmpty ? option.displayName : seedParts.joined(separator: "|")
        let trimmedRemoteID = option.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteID = trimmedRemoteID.isEmpty ? nil : trimmedRemoteID
        return Person(
            id: Person.stableID(for: seed),
            displayName: option.displayName,
            avatarURL: option.avatarURL,
            login: option.login,
            remoteID: remoteID
        )
    }
}

enum IssuePriority: Hashable, Sendable, Codable, RawRepresentable {
    case critical
    case high
    case normal
    case low
    case custom(String)

    static var allCases: [IssuePriority] {
        [.critical, .high, .normal, .low]
    }

    static var fallbackCases: [IssuePriority] {
        allCases
    }

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = IssuePriority.normalizedKey(trimmed)
        if let exact = IssuePriority.exactCategory(for: key) {
            self = exact
        } else {
            self = .custom(trimmed)
        }
    }

    var rawValue: String {
        switch self {
        case .critical:
            return "critical"
        case .high:
            return "high"
        case .normal:
            return "normal"
        case .low:
            return "low"
        case .custom(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "custom" : trimmed
        }
    }

    static func from(apiName: String?) -> IssuePriority {
        guard let apiName, let priority = IssuePriority(rawValue: apiName) else {
            return .normal
        }
        return priority
    }

    var displayName: String {
        switch self {
        case .critical: return "Critical"
        case .high: return "High"
        case .normal: return "Normal"
        case .low: return "Low"
        case .custom(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Unknown" : trimmed
        }
    }

    var normalizedKey: String {
        IssuePriority.normalizedKey(rawValue)
    }

    var sortRank: Int {
        switch semantic {
        case .critical: return 4
        case .high: return 3
        case .normal: return 2
        case .low: return 1
        case .custom: return 0
        }
    }

    var isNormalSemantic: Bool {
        semantic == .normal
    }

    var isTopPriority: Bool {
        semantic == .critical
    }

    static func deduplicated(_ priorities: [IssuePriority]) -> [IssuePriority] {
        var seen = Set<String>()
        var unique: [IssuePriority] = []
        for priority in priorities {
            let key = priority.normalizedKey
            if seen.insert(key).inserted {
                unique.append(priority)
            }
        }
        return unique
    }

    static func sortedUnique(_ priorities: [IssuePriority]) -> [IssuePriority] {
        let unique = deduplicated(priorities)
        return unique.sorted { left, right in
            if left.sortRank != right.sortRank {
                return left.sortRank < right.sortRank
            }
            return left.displayName.localizedCaseInsensitiveCompare(right.displayName) == .orderedAscending
        }
    }

    static func from(displayName: String) -> IssuePriority? {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return IssuePriority(rawValue: trimmed) ?? .custom(trimmed)
    }

    init(option: IssueFieldOption) {
        let candidate = option.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = option.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = candidate.isEmpty ? fallback : candidate
        self = IssuePriority(rawValue: resolved) ?? .custom(resolved)
    }

    static func == (lhs: IssuePriority, rhs: IssuePriority) -> Bool {
        lhs.normalizedKey == rhs.normalizedKey
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(normalizedKey)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = IssuePriority(rawValue: raw) ?? .custom(raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

private extension IssuePriority {
    enum Semantic {
        case critical
        case high
        case normal
        case low
        case custom
    }

    static let exactCriticalKeys: Set<String> = ["critical"]
    static let exactHighKeys: Set<String> = ["high"]
    static let exactNormalKeys: Set<String> = ["normal"]
    static let exactLowKeys: Set<String> = ["low"]

    static func normalizedKey(_ value: String) -> String {
        let lowered = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scalars = lowered.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    static func exactCategory(for key: String) -> IssuePriority? {
        if exactCriticalKeys.contains(key) { return .critical }
        if exactHighKeys.contains(key) { return .high }
        if exactNormalKeys.contains(key) { return .normal }
        if exactLowKeys.contains(key) { return .low }
        return nil
    }

    static func heuristicCategory(for key: String) -> Semantic {
        if exactCriticalKeys.contains(key) || key.contains("critical") || key.contains("block") || key.contains("urgent") || key.contains("showstopper") {
            return .critical
        }
        if exactHighKeys.contains(key) || key.contains("high") || key.contains("major") || key.contains("important") {
            return .high
        }
        if exactLowKeys.contains(key) || key.contains("low") || key.contains("minor") || key.contains("trivial") {
            return .low
        }
        if exactNormalKeys.contains(key) || key.contains("normal") || key.contains("medium") || key.contains("default") {
            return .normal
        }
        return .custom
    }

    var semantic: Semantic {
        switch self {
        case .critical: return .critical
        case .high: return .high
        case .normal: return .normal
        case .low: return .low
        case .custom(let value):
            return IssuePriority.heuristicCategory(for: IssuePriority.normalizedKey(value))
        }
    }
}

enum IssueStatus: Hashable, Sendable, Codable, CaseIterable, RawRepresentable {
    case open
    case inProgress
    case inReview
    case blocked
    case done
    case custom(String)

    static var allCases: [IssueStatus] {
        [.open, .inProgress, .inReview, .blocked, .done]
    }

    static var fallbackCases: [IssueStatus] {
        allCases
    }

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = IssueStatus.normalizedKey(trimmed)
        if let exact = IssueStatus.exactCategory(for: key) {
            self = exact
        } else {
            self = .custom(trimmed)
        }
    }

    var rawValue: String {
        switch self {
        case .open:
            return "open"
        case .inProgress:
            return "inProgress"
        case .inReview:
            return "inReview"
        case .blocked:
            return "blocked"
        case .done:
            return "done"
        case .custom(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "custom" : trimmed
        }
    }

    static func from(apiName: String?) -> IssueStatus {
        guard let apiName, let status = IssueStatus(rawValue: apiName) else {
            return .open
        }
        return status
    }

    var displayName: String {
        switch self {
        case .open: return "Open"
        case .inProgress: return "In Progress"
        case .inReview: return "In Review"
        case .blocked: return "Blocked"
        case .done: return "Done"
        case .custom(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Unknown" : trimmed
        }
    }

    var normalizedKey: String {
        IssueStatus.normalizedKey(rawValue)
    }

    var sortRank: Int {
        switch self {
        case .open: return 0
        case .inProgress: return 1
        case .inReview: return 2
        case .blocked: return 3
        case .done: return 4
        case .custom: return 10
        }
    }

    var isClosed: Bool {
        semantic == .done
    }

    static func deduplicated(_ statuses: [IssueStatus]) -> [IssueStatus] {
        var seen = Set<String>()
        var unique: [IssueStatus] = []
        for status in statuses {
            let key = status.normalizedKey
            if seen.insert(key).inserted {
                unique.append(status)
            }
        }
        return unique
    }

    static func sortedUnique(_ statuses: [IssueStatus]) -> [IssueStatus] {
        let unique = deduplicated(statuses)
        return unique.sorted { left, right in
            if left.sortRank != right.sortRank {
                return left.sortRank < right.sortRank
            }
            return left.displayName.localizedCaseInsensitiveCompare(right.displayName) == .orderedAscending
        }
    }

    static func == (lhs: IssueStatus, rhs: IssueStatus) -> Bool {
        lhs.normalizedKey == rhs.normalizedKey
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(normalizedKey)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = IssueStatus(rawValue: raw) ?? .custom(raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

private extension IssueStatus {
    enum Semantic {
        case open
        case inProgress
        case inReview
        case blocked
        case done
        case custom
    }

    static let exactOpenKeys: Set<String> = ["open", "new", "todo", "backlog"]
    static let exactInProgressKeys: Set<String> = ["inprogress", "doing", "implementation"]
    static let exactInReviewKeys: Set<String> = ["inreview", "codereview", "qa", "testing"]
    static let exactBlockedKeys: Set<String> = ["blocked", "onhold", "stuck"]
    static let exactDoneKeys: Set<String> = ["done", "fixed", "resolved", "closed", "completed"]

    static func normalizedKey(_ value: String) -> String {
        let lowered = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scalars = lowered.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    static func exactCategory(for key: String) -> IssueStatus? {
        if exactOpenKeys.contains(key) { return .open }
        if exactInProgressKeys.contains(key) { return .inProgress }
        if exactInReviewKeys.contains(key) { return .inReview }
        if exactBlockedKeys.contains(key) { return .blocked }
        if exactDoneKeys.contains(key) { return .done }
        return nil
    }

    static func heuristicCategory(for key: String) -> Semantic {
        if exactOpenKeys.contains(key) { return .open }
        if exactInProgressKeys.contains(key) || key.contains("progress") { return .inProgress }
        if exactInReviewKeys.contains(key) || key.contains("review") || key.contains("qa") || key.contains("test") {
            return .inReview
        }
        if exactBlockedKeys.contains(key) || key.contains("block") || key.contains("hold") || key.contains("stuck") {
            return .blocked
        }
        if exactDoneKeys.contains(key) || key.contains("done") || key.contains("resolve") || key.contains("close") {
            return .done
        }
        return .custom
    }

    var semantic: Semantic {
        switch self {
        case .open: return .open
        case .inProgress: return .inProgress
        case .inReview: return .inReview
        case .blocked: return .blocked
        case .done: return .done
        case .custom(let value):
            return IssueStatus.heuristicCategory(for: IssueStatus.normalizedKey(value))
        }
    }
}

extension IssueStatus {
    init(option: IssueFieldOption) {
        let candidate = option.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = option.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = candidate.isEmpty ? fallback : candidate
        self = IssueStatus(rawValue: resolved) ?? .custom(resolved)
    }
}
