import Foundation

struct TodoAccount: Sendable {
    let id: UUID
    let alias: String
    let label: String
    let baseURL: URL
    let lookup: TodoIssueLookup

    static func isValidAlias(_ name: String) -> Bool {
        name.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) != nil
    }

    // Keep an alias stable when another account is added, removed or activated.
    // Previously issued names stay reserved so old documents cannot silently change servers.
    static func alias(for account: StoredAccount, defaults: UserDefaults, preferred: String? = nil) -> String {
        let key = "YouTrek.AccountAliases"
        var aliases = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        let id = account.id.uuidString
        if let existing = aliases[id] { return existing }
        let host = account.apiBaseURL?.host?.split(separator: ".").first.map(String.init)
        let name = (preferred ?? host ?? "youtrack").lowercased()
        let stem = isValidAlias(name) ? name : "youtrack"
        var alias = stem
        var number = 1
        while aliases.values.contains(alias) {
            number += 1
            alias = "\(stem)-\(number)"
        }
        aliases[id] = alias
        defaults.set(aliases, forKey: key)
        return alias
    }

    @MainActor
    static func live(_ stored: StoredAccount, configuration: AppConfigurationStore, defaults: UserDefaults) -> Self? {
        guard let url = stored.apiBaseURL, let host = url.host else { return nil }
        let alias = alias(for: stored, defaults: defaults)
        let identity = stored.login ?? stored.displayName
        let label = [alias, identity, host].compactMap { $0 }.joined(separator: " · ")
        return Self(id: stored.id, alias: alias, label: label, baseURL: url,
                    lookup: .live(account: stored, configuration: configuration))
    }
}

struct TodoIssueReference: Hashable, Sendable {
    let accountID: UUID
    let id: String
}

struct TodoIssueMatch {
    let reference: TodoIssueReference
    let range: NSRange
    let hasAlias: Bool
    let url: URL
}

struct TodoAccounts: Sendable {
    var all: [TodoAccount] = []
    var defaultID: UUID?

    func account(_ id: UUID?) -> TodoAccount? { all.first { $0.id == id } }

    // Consume a whole URL before considering bare IDs. An unknown server or
    // explicit alias must never trigger a request against the default account.
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?i:https?://)[^\s<>()\[\]"]+|(?:\b([\w.-]+):)?(\#(RegexTodoIssueIDParser.pattern))"#
    )

    @MainActor
    func matches(in markdown: String) -> [TodoIssueMatch] {
        guard !all.isEmpty else { return [] }
        let text = markdown as NSString
        return Self.pattern.matches(in: markdown, range: NSRange(location: 0, length: text.length)).compactMap { match in
            let account: TodoAccount?
            let id: String
            var range = match.range
            if match.range(at: 2).location == NSNotFound {
                let raw = text.substring(with: range).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?"))
                guard let url = URL(string: raw), let issue = url.pathComponents.lastIndex(of: "issue"),
                      issue + 1 < url.pathComponents.count else { return nil }
                id = url.pathComponents[issue + 1]
                guard RegexTodoIssueIDParser().issueIDs(in: id) == [id] else { return nil }
                let candidates = all.filter { candidate in
                    guard let link = StoredAccount.issueWebURL(readableID: id, baseURL: candidate.baseURL) else { return false }
                    return link.scheme?.lowercased() == url.scheme?.lowercased()
                        && link.host?.lowercased() == url.host?.lowercased() && link.port == url.port
                        && link.pathComponents == Array(url.pathComponents.prefix(issue + 2))
                }
                account = candidates.count == 1 ? candidates.first : candidates.first { $0.id == defaultID }
                range.length = raw.utf16.count
            } else {
                id = text.substring(with: match.range(at: 2))
                if match.range(at: 1).location != NSNotFound {
                    let alias = text.substring(with: match.range(at: 1)).lowercased()
                    account = all.first { $0.alias == alias }
                } else {
                    account = self.account(defaultID)
                }
            }
            guard let account, let url = StoredAccount.issueWebURL(readableID: id, baseURL: account.baseURL) else { return nil }
            return TodoIssueMatch(reference: .init(accountID: account.id, id: id), range: range,
                                  hasAlias: match.range(at: 1).location != NSNotFound, url: url)
        }
    }
}
