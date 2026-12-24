import Foundation

protocol TodoIssueIDParsing {
    func issueIDs(in markdown: String) -> Set<String>
}

struct RegexTodoIssueIDParser: TodoIssueIDParsing {
    static let pattern = #"\b[A-Z][A-Z0-9]+-\d+\b"#
    private static let regex = try! NSRegularExpression(pattern: pattern)

    func matches(in markdown: String) -> [(id: String, range: NSRange)] {
        let text = markdown as NSString
        return Self.regex.matches(in: markdown, range: NSRange(location: 0, length: text.length)).map {
            (text.substring(with: $0.range), $0.range)
        }
    }

    func issueIDs(in markdown: String) -> Set<String> {
        Set(matches(in: markdown).map(\.id))
    }
}
