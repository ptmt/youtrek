import Foundation

struct TodoListDocument: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let fileName: String
    let updatedAt: Date
}

struct TodoIssueInlineStyle: Hashable, Sendable {
    let issueID: String
    let status: IssueStatus

    var isClosed: Bool {
        status.isClosed
    }
}

struct TodoUncommittedChange: Identifiable, Equatable, Sendable {
    let id: UUID
    let summary: String
    let createdAt: Date
}
