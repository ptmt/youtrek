import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let todoMarkdown = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
}

struct MarkdownCopy: FileDocument {
    static let readableContentTypes = [UTType.todoMarkdown]
    let text: String

    init(_ text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let value = String(data: data, encoding: .utf8)
        else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        text = value
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// UIDocument coordinates writes with Files providers and reloads external edits.
final class MobileTodoDocument: UIDocument {
    private(set) var markdown = ""
    var onReload: (() -> Void)?
    var onError: ((Error) -> Void)?

    override func load(fromContents contents: Any, ofType typeName: String?) throws {
        guard let data = contents as? Data, let text = String(data: data, encoding: .utf8)
        else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        markdown = text
        onReload?()
    }

    override func contents(forType typeName: String) throws -> Any { Data(markdown.utf8) }

    func edit(_ text: String) {
        markdown = text
        updateChangeCount(.done)
    }

    override func handleError(_ error: Error, userInteractionPermitted: Bool) {
        onError?(error)
        super.handleError(error, userInteractionPermitted: userInteractionPermitted)
    }
}

@MainActor
final class MobileTodoLibrary: ObservableObject {
    struct Section: Identifiable {
        let store: TodoListMarkdownStore
        var lists: [TodoListDocument]
        var id: UUID? { store.accountID }
    }

    @Published private(set) var sections: [Section] = []
    @Published private(set) var document: MobileTodoDocument?
    @Published private(set) var title = "To-do"
    @Published private(set) var defaultID: UUID?
    @Published private(set) var opening = false
    @Published private(set) var revision = UUID()
    @Published var errorMessage: String?

    private var currentStore: TodoListMarkdownStore?
    private var scopedURL: URL?
    private var pendingSave: Task<Void, Never>?
    private(set) var selectTitle = false
    private let defaults: UserDefaults
    private let baseDirectory: URL?

    init(defaults: UserDefaults = .standard, baseDirectory: URL? = nil) {
        self.defaults = defaults
        self.baseDirectory = baseDirectory
    }

    var settingsKey: String {
        guard let url = document?.fileURL else { return "" }
        if let store = currentStore, let id = store.documentID(for: url) {
            return "\(store.accountID?.uuidString ?? "local").\(id.uuidString)"
        }
        return url.standardizedFileURL.absoluteString
    }

    func configure(_ accounts: TodoAccounts) async {
        let ids = [accounts.defaultID] + (accounts.all.map { Optional($0.id) } + [nil]).filter { $0 != accounts.defaultID }
        sections = ids.map { id in
            sections.first(where: { $0.id == id })
                ?? Section(store: TodoListMarkdownStore(accountID: id, baseDirectory: baseDirectory), lists: [])
        }
        await refresh()
        if document == nil, !opening, errorMessage == nil {
            if let recent = sections.compactMap({ section in
                section.lists.first.map { (section.store, $0) }
            }).max(by: { $0.1.updatedAt < $1.1.updatedAt }) {
                await open(recent.0.documentURL(for: recent.1.id), accounts: accounts)
            } else {
                await create(accounts: accounts, initial: true)
            }
        } else if defaultID == nil, let id = accounts.defaultID {
            setDefault(id)
        }
    }

    func refresh() async {
        for section in sections {
            do {
                let lists = try await section.store.listDocuments()
                if let index = sections.firstIndex(where: { $0.store === section.store }) {
                    sections[index].lists = lists
                }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func create(accounts: TodoAccounts, initial: Bool = false, store: TodoListMarkdownStore? = nil) async {
        guard !opening, let source = store ?? currentStore ?? sections.first?.store else { return }
        opening = true
        defer { opening = false }
        do {
            let item = try await source.createDocument(named: initial ? "To-do" : "Untitled", body: "- [ ] ")
            await switchDocument(source.documentURL(for: item.id), accounts: accounts, selectTitle: !initial)
        } catch { errorMessage = error.localizedDescription }
    }

    func open(_ url: URL, accounts: TodoAccounts) async {
        guard !opening, url != document?.fileURL else { return }
        opening = true
        defer { opening = false }
        await switchDocument(url, accounts: accounts, selectTitle: false)
    }

    private func switchDocument(_ url: URL, accounts: TodoAccounts, selectTitle: Bool) async {
        guard ["md", "markdown"].contains(url.pathExtension.lowercased()) else {
            errorMessage = "Choose a Markdown file (.md or .markdown)."
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        let next = MobileTodoDocument(fileURL: url)
        guard await next.open() else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            errorMessage = "Couldn’t open \(url.lastPathComponent). Choose a UTF-8 Markdown file."
            return
        }
        pendingSave?.cancel()
        if let document, !(await document.close()) {
            _ = await next.close()
            if scoped { url.stopAccessingSecurityScopedResource() }
            errorMessage = "Couldn’t save this list. Save a copy before switching lists."
            return
        }
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = scoped ? url : nil
        document = next
        currentStore = sections.first { $0.store.documentID(for: url) != nil }?.store
        self.selectTitle = selectTitle
        let saved = defaults.string(forKey: "YouTrek.DefaultAccount." + settingsKey).flatMap(UUID.init(uuidString:))
        defaultID = saved ?? currentStore?.accountID ?? accounts.defaultID
        if let defaultID { setDefault(defaultID) }
        next.onReload = { [weak self] in
            self?.selectTitle = false
            self?.revision = UUID()
            self?.updateTitle()
        }
        next.onError = { [weak self] error in self?.errorMessage = error.localizedDescription }
        revision = UUID()
        updateTitle()
        await refresh()
    }

    func setDefault(_ id: UUID) {
        defaultID = id
        defaults.set(id.uuidString, forKey: "YouTrek.DefaultAccount." + settingsKey)
    }

    private func updateTitle() {
        guard let document else { return }
        let name: String
        if let id = currentStore?.documentID(for: document.fileURL) {
            name = TodoListMarkdownStore.parsedName(from: document.markdown, fallbackID: id)
        } else {
            let first = document.markdown.split(maxSplits: 1, whereSeparator: \.isNewline).first ?? ""
            let heading = first.hasPrefix("# ") ? first.dropFirst(2).trimmingCharacters(in: .whitespaces) : ""
            name = heading.isEmpty ? document.fileURL.deletingPathExtension().lastPathComponent : heading
        }
        if name != title { title = name }
    }

    func edit(_ text: String) {
        document?.edit(text)
        updateTitle()
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.save()
        }
    }

    func save() {
        guard let document, document.hasUnsavedChanges else { return }
        document.autosave { [weak self] success in
            if !success {
                Task { @MainActor in self?.errorMessage = "Couldn’t save the list. Try again or save a copy." }
            }
        }
    }
}
