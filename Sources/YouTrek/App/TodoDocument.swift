import AppKit
import Synchronization

/// Each window or tab owns a single Markdown document. AppKit coordinates reads,
/// saves, reverts and the decision to close a document with outstanding changes.
final class TodoDocument: NSDocument {
    nonisolated static let markdownType = "net.daringfireball.markdown"
    override nonisolated class var autosavesInPlace: Bool { true }
    override class var readableTypes: [String] { [markdownType] }
    override class var writableTypes: [String] { [markdownType] }

    weak var library: TodoDocumentController?
    private nonisolated let source = Mutex("")
    private var pendingSave: Task<Void, Never>?

    var markdown: String { source.withLock { $0 } }

    var listStore: TodoListMarkdownStore? {
        guard let fileURL else { return nil }
        return library?.store(containing: fileURL)
    }

    var listID: UUID? {
        guard let fileURL else { return nil }
        return listStore?.documentID(for: fileURL)
    }

    var listName: String {
        if let listID { return TodoListMarkdownStore.parsedName(from: markdown, fallbackID: listID) }
        let heading = markdown.split(maxSplits: 1, whereSeparator: \.isNewline).first
        if let heading, heading.hasPrefix("# ") {
            let name = heading.dropFirst(2).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return name }
        }
        return fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
    }

    override nonisolated func read(from data: Data, ofType typeName: String) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        source.withLock { $0 = text }
    }

    override func data(ofType typeName: String) throws -> Data {
        return Data(markdown.utf8)
    }

    override func makeWindowControllers() {
        guard let library else { return }
        let controller = TodoWindowController(library: library)
        addWindowController(controller)
        controller.display(self)
    }

    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try super.revert(toContentsOf: url, ofType: typeName)
        for case let controller as TodoWindowController in windowControllers {
            controller.display(self)
        }
    }

    func edited(_ text: String) {
        source.withLock { $0 = text }
        // NSTextView can coalesce keystrokes across an autosave. Track the content
        // changes directly, including those produced by undo and redo.
        updateChangeCount(.changeDone)
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, self.hasUnautosavedChanges else { return }
            do { try await self.autosave(withImplicitCancellability: true) }
            catch { self.presentError(error) }
        }
    }

    override func close() {
        pendingSave?.cancel()
        super.close()
    }
}

final class TodoDocumentController: NSDocumentController {
    // AppKit supports one shared document controller per application.
    static let instance = TodoDocumentController()
    private(set) var store = TodoListMarkdownStore(accountID: nil)
    private(set) var accounts = TodoAccounts()
    private(set) var defaults = UserDefaults.standard
    private var stores: [TodoListMarkdownStore] = []
    private(set) var sections: [(store: TodoListMarkdownStore, lists: [TodoListDocument])] = []

    func configure(store: TodoListMarkdownStore, accounts: TodoAccounts = TodoAccounts(),
                   additionalStores: [TodoListMarkdownStore] = [], defaults: UserDefaults = .standard) {
        self.store = store
        self.accounts = accounts
        self.defaults = defaults
        stores = [store] + additionalStores
        sections = []
    }

    func store(containing url: URL) -> TodoListMarkdownStore? {
        stores.first { $0.documentID(for: url) != nil }
    }

    func loadAccounts(from configuration: AppConfigurationStore) {
        let active = configuration.cachedActiveAccountID()
        let connected = configuration.cachedAccounts().compactMap {
            TodoAccount.live($0, configuration: configuration, defaults: defaults)
        }
        let accounts = TodoAccounts(all: connected, defaultID: active)
        let ids = connected.map { Optional($0.id) } + [nil]
        let others = ids.filter { $0 != active }.map { TodoListMarkdownStore(accountID: $0) }
        configure(store: TodoListMarkdownStore(accountID: active), accounts: accounts, additionalStores: others)
        for document in documents {
            for case let controller as TodoWindowController in document.windowControllers {
                controller.reloadAccounts()
            }
        }
        Task { await refreshLists() }
    }

    override func noteNewRecentDocumentURL(_ url: URL) {
        // The list menu already shows the names of app-managed UUID files.
        guard store(containing: url) == nil else { return }
        super.noteNewRecentDocumentURL(url)
    }

    // The SwiftPM executable can also open the library without an app bundle.
    override func typeForContents(of url: URL) throws -> String {
        if ["md", "markdown"].contains(url.pathExtension.lowercased()) { return TodoDocument.markdownType }
        return try super.typeForContents(of: url)
    }

    override func documentClass(forType typeName: String) -> AnyClass? {
        typeName == TodoDocument.markdownType ? TodoDocument.self : super.documentClass(forType: typeName)
    }

    override func addDocument(_ document: NSDocument) {
        (document as? TodoDocument)?.library = self
        super.addDocument(document)
    }

    func refreshLists() async {
        let primary = store
        var updated: [(TodoListMarkdownStore, [TodoListDocument])] = []
        for source in stores {
            guard let lists = try? await source.listDocuments(), !lists.isEmpty else { continue }
            updated.append((source, lists))
        }
        if primary === store { sections = updated }
    }

    @objc override func newDocument(_ sender: Any?) {
        let active = (NSApp.keyWindow?.windowController as? TodoWindowController)?.document as? TodoDocument
        showList(create: true, source: active?.listStore)
    }

    func showList(id: UUID? = nil, create: Bool = false, tabOf parent: NSWindow? = nil,
                  source: TodoListMarkdownStore? = nil) {
        Task {
            do { try await openList(id: id, create: create, tabOf: parent, source: source) }
            catch { presentError(error) }
        }
    }

    @discardableResult
    func openList(id: UUID? = nil, create: Bool = false, tabOf parent: NSWindow? = nil,
                  source: TodoListMarkdownStore? = nil) async throws -> TodoWindowController {
        let source = source ?? store
        let lists = try await source.listDocuments()
        let list: TodoListDocument
        if let id {
            guard let found = lists.first(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
            list = found
        } else if !create, let first = lists.first {
            list = first
        } else {
            list = try await source.createDocument(named: create ? "Untitled" : "To-do", body: "- [ ] ")
        }
        await refreshLists()
        let url = source.documentURL(for: list.id)
        let (document, alreadyOpen) = try await openDocument(withContentsOf: url, display: false)
        if document.windowControllers.isEmpty { document.makeWindowControllers() }
        guard let controller = document.windowControllers.first as? TodoWindowController,
              let window = controller.window else { throw CocoaError(.fileReadUnknown) }
        if !alreadyOpen, let parent, parent.isVisible {
            parent.addTabbedWindow(window, ordered: .above)
        }
        document.showWindows()
        window.makeKeyAndOrderFront(nil)
        if create {
            controller.editor.setSelectedRange(NSRange(location: 2, length: list.name.utf16.count))
        }
        return controller
    }
}
