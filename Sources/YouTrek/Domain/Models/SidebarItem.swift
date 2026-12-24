import Foundation

struct SidebarItem: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case inbox
        case assignedToMe
        case createdByMe
        case todoList
        case board
        case savedSearch
        case draft
    }

    let id: String
    let kind: Kind
    let title: String
    let query: IssueQuery
    let board: IssueBoard?

    var isInbox: Bool { kind == .inbox }
    var isBoard: Bool { kind == .board }
    var isSavedSearch: Bool { kind == .savedSearch }
    var isDraft: Bool { kind == .draft }
    var isTodoList: Bool { kind == .todoList }
    var savedQueryID: String? {
        guard isSavedSearch, id.hasPrefix("saved:") else { return nil }
        return String(id.dropFirst("saved:".count))
    }
    var boardID: String? {
        guard isBoard, id.hasPrefix("board:") else { return nil }
        return String(id.dropFirst("board:".count))
    }
    var draftID: UUID? {
        guard isDraft, id.hasPrefix("draft:") else { return nil }
        return UUID(uuidString: String(id.dropFirst("draft:".count)))
    }
    var todoListID: UUID? {
        guard isTodoList, id.hasPrefix("todo-list:") else { return nil }
        return UUID(uuidString: String(id.dropFirst("todo-list:".count)))
    }
}

extension SidebarItem {
    static func == (lhs: SidebarItem, rhs: SidebarItem) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    // `==` compares only `id` (selection identity); use this when deciding
    // whether a payload change (rename, query, board metadata) must republish.
    func hasSameContent(as other: SidebarItem) -> Bool {
        id == other.id
            && kind == other.kind
            && title == other.title
            && query == other.query
            && board == other.board
    }
}

struct SidebarSection: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let items: [SidebarItem]
    let emptyMessage: String?

    init(id: String, title: String, items: [SidebarItem], emptyMessage: String? = nil) {
        self.id = id
        self.title = title
        self.items = items
        self.emptyMessage = emptyMessage
    }

    func hasSameContent(as other: SidebarSection) -> Bool {
        id == other.id
            && title == other.title
            && emptyMessage == other.emptyMessage
            && items.count == other.items.count
            && zip(items, other.items).allSatisfy { $0.hasSameContent(as: $1) }
    }
}

extension SidebarItem {
    static func inbox(page: IssueQuery.Page) -> SidebarItem {
        SidebarItem(
            id: "smart:inbox",
            kind: .inbox,
            title: "Inbox",
            query: IssueQuery(
                rawQuery: nil,
                search: "",
                filters: ["for: me", "#Unresolved"],
                sort: .updated(descending: true),
                page: page
            ),
            board: nil
        )
    }

    static func todoList(_ list: TodoListDocument, page: IssueQuery.Page) -> SidebarItem {
        SidebarItem(
            id: "todo-list:\(list.id.uuidString)",
            kind: .todoList,
            title: list.name,
            query: IssueQuery(
                rawQuery: nil,
                search: "",
                filters: [],
                sort: .updated(descending: true),
                page: page
            ),
            board: nil
        )
    }

    static func assignedToMe(page: IssueQuery.Page) -> SidebarItem {
        SidebarItem(
            id: "smart:assigned",
            kind: .assignedToMe,
            title: "Assigned to Me",
            query: IssueQuery(
                rawQuery: nil,
                search: "",
                filters: ["assignee: me"],
                sort: .updated(descending: true),
                page: page
            ),
            board: nil
        )
    }

    static func createdByMe(page: IssueQuery.Page) -> SidebarItem {
        SidebarItem(
            id: "smart:created",
            kind: .createdByMe,
            title: "Created by Me",
            query: IssueQuery(
                rawQuery: nil,
                search: "",
                filters: ["reporter: me"],
                sort: .updated(descending: true),
                page: page
            ),
            board: nil
        )
    }

    static func savedSearch(_ savedQuery: SavedQuery, page: IssueQuery.Page) -> SidebarItem {
        SidebarItem(
            id: "saved:\(savedQuery.id)",
            kind: .savedSearch,
            title: savedQuery.name,
            query: IssueQuery.saved(savedQuery.query, page: page),
            board: nil
        )
    }

    static func board(_ board: IssueBoard, page: IssueQuery.Page) -> SidebarItem {
        SidebarItem(
            id: "board:\(board.id)",
            kind: .board,
            title: board.name,
            query: IssueQuery(
                rawQuery: IssueQuery.boardQuery(boardName: board.name, sprintName: nil),
                search: "",
                filters: [],
                sort: .updated(descending: true),
                page: page
            ),
            board: board
        )
    }

    static func draft(_ record: IssueDraftRecord, page: IssueQuery.Page) -> SidebarItem {
        let trimmedTitle = record.draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedTitle.isEmpty ? "Untitled Draft" : trimmedTitle
        return SidebarItem(
            id: "draft:\(record.id.uuidString)",
            kind: .draft,
            title: title,
            query: IssueQuery(
                rawQuery: nil,
                search: "",
                filters: [],
                sort: .updated(descending: true),
                page: page
            ),
            board: nil
        )
    }
}
