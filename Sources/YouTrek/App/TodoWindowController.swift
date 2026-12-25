import AppKit

final class TodoWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuDelegate {
    private weak var library: TodoDocumentController?
    private let lists = NSPopUpButton(frame: .zero, pullsDown: true)
    private let textUndoManager = UndoManager()
    private let progress = NSTextField(labelWithString: "")
    private let createIssue = NSButton(title: "Create Issue…", target: nil, action: nil)
    let editor = TodoTextView(frame: .zero)
    let smartAreas: TodoSmartAreas
    private(set) var defaultAccountID: UUID?
    private var defaultKey: String { "YouTrek.DefaultAccount." + (todo?.fileURL?.standardizedFileURL.absoluteString ?? "") }
    private var todo: TodoDocument? { document as? TodoDocument }

    init(library: TodoDocumentController) {
        self.library = library
        smartAreas = TodoSmartAreas(defaults: library.defaults)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.tabbingIdentifier = "YouTrek.Todo"
        window.tabbingMode = .automatic
        window.contentMinSize = NSSize(width: 380, height: 240)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        if library.documents.count <= 1 { window.setFrameAutosaveName("YouTrek.TodoWindow") }

        let scroll = NSScrollView(frame: window.contentLayoutRect)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        editor.frame = NSRect(origin: .zero, size: scroll.contentSize)
        editor.configure()
        editor.issueDefaults = library.defaults
        editor.onEdit = { [weak self] in self?.didEdit() }
        scroll.documentView = editor
        let content = TodoWorkspace(scroll: scroll, smartAreas: smartAreas)
        window.contentView = content
        smartAreas.onChange = { [weak content, weak editor] in
            content?.needsLayout = true
            content?.layoutSubtreeIfNeeded()
            if let editor { editor.scrollRangeToVisible(editor.selectedRange()) }
        }
        window.initialFirstResponder = editor

        lists.addItem(withTitle: "Untitled")
        lists.menu?.delegate = self
        lists.cell?.lineBreakMode = .byTruncatingTail
        lists.widthAnchor.constraint(lessThanOrEqualToConstant: 205).isActive = true
        lists.setAccessibilityLabel("Current todo list")
        progress.font = .systemFont(ofSize: 12, weight: .medium)
        progress.textColor = .secondaryLabelColor
        createIssue.target = editor
        createIssue.action = #selector(TodoTextView.createIssue(_:))
        createIssue.toolTip = "Create YouTrack issue from selection (⇧⌘I)"
        createIssue.bezelStyle = .rounded
        createIssue.sizeToFit()
        NotificationCenter.default.addObserver(self, selector: #selector(updateSelectionAction),
                                               name: NSTextView.didChangeSelectionNotification, object: editor)
        let toolbar = NSToolbar(identifier: "TodoToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbarStyle = .unifiedCompact
        window.toolbar = toolbar
        window.titleVisibility = .hidden
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static let listItem = NSToolbarItem.Identifier("Lists")
    private static let progressItem = NSToolbarItem.Identifier("Progress")
    private static let addItem = NSToolbarItem.Identifier("AddTask")

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.listItem, .flexibleSpace, Self.progressItem, Self.addItem]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case Self.listItem:
            item.label = lists.title
            item.visibilityPriority = .high
            item.view = lists
        case Self.progressItem:
            item.label = "Progress"
            item.view = progress
        case Self.addItem:
            item.label = "Add Task"
            item.toolTip = "Add task (⇧⌘↩)"
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: item.label)
            item.target = editor
            item.action = #selector(TodoTextView.addTask(_:))
        default: return nil
        }
        return item
    }

    func display(_ document: TodoDocument) {
        reloadAccounts()
        editor.display(document.markdown)
        updateSummary()
        if let menu = lists.menu { menuNeedsUpdate(menu) }
    }

    func reloadAccounts() {
        guard let library, let todo, let url = todo.fileURL else { return }
        let key = todo.listID?.uuidString ?? url.standardizedFileURL.absoluteString
        let owner = todo.listStore?.accountID
        let saved = library.defaults.string(forKey: defaultKey).flatMap(UUID.init(uuidString:))
        let id = saved ?? owner ?? library.accounts.defaultID
        var accounts = library.accounts
        accounts.defaultID = id
        defaultAccountID = id
        if let id { library.defaults.set(id.uuidString, forKey: defaultKey) }
        editor.setAccounts(accounts)
        updateSelectionAction()
        // Preserve the original query scope for external files across default changes.
        var scope = owner
        if todo.listStore == nil {
            let scopeKey = defaultKey + ".owner"
            if let stored = library.defaults.string(forKey: scopeKey) {
                scope = UUID(uuidString: stored)
            } else {
                scope = id
                library.defaults.set(scope?.uuidString ?? "local", forKey: scopeKey)
            }
        }
        smartAreas.open(documentKey: key, accountID: scope, accounts: accounts)
    }

    func setDefaultAccount(_ id: UUID) {
        guard let library, library.accounts.account(id) != nil else { return }
        library.defaults.set(id.uuidString, forKey: defaultKey)
        defaultAccountID = id
        var accounts = library.accounts
        accounts.defaultID = id
        editor.setAccounts(accounts)
        updateSelectionAction()
        smartAreas.setDefaultAccount(id)
    }

    override func windowTitle(forDocumentDisplayName displayName: String) -> String {
        todo?.listName ?? displayName
    }

    override func newWindowForTab(_ sender: Any?) {
        library?.showList(create: true, tabOf: window, source: todo?.listStore)
    }

    @objc private func selectList(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, let source = library?.store(containing: url),
              let id = source.documentID(for: url) else { return }
        library?.showList(id: id, tabOf: window, source: source)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let library, menu === lists.menu else { return }
        while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
        let open = library.documents.compactMap { $0 as? TodoDocument }
        for section in library.sections {
            if library.sections.count > 1 {
                let owner = library.accounts.account(section.store.accountID)?.label ?? "Local"
                menu.addItem(.sectionHeader(title: owner))
            }
            for list in section.lists {
                let url = section.store.documentURL(for: list.id).standardizedFileURL
                let name = open.first(where: { $0.fileURL?.standardizedFileURL == url })?.listName ?? list.name
                let item = menu.addItem(withTitle: name, action: #selector(selectList(_:)), keyEquivalent: "")
                item.representedObject = url
                item.target = self
                item.state = url == todo?.fileURL?.standardizedFileURL ? .on : .off
            }
        }
        if !library.sections.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "New List", action: #selector(NSDocumentController.newDocument(_:)), keyEquivalent: "n").target = library
        menu.addItem(withTitle: "Open…", action: #selector(NSDocumentController.openDocument(_:)), keyEquivalent: "o").target = library
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        textUndoManager
    }

    func windowDidBecomeKey(_ notification: Notification) {
        Task { [weak library] in await library?.refreshLists() }
    }

    @objc private func updateSelectionAction() {
        guard let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == Self.progressItem }) else { return }
        let showAction = editor.canCreateIssue
        let view: NSView = showAction ? createIssue : progress
        guard item.view !== view else { return }
        item.label = showAction ? createIssue.title : "Progress"
        item.view = view
    }

    private func updateSummary() {
        guard let name = todo?.listName else { return }
        if lists.title != name || window?.title != name {
            lists.item(at: 0)?.title = name
            if let url = todo?.fileURL?.standardizedFileURL {
                lists.itemArray.first { $0.representedObject as? URL == url }?.title = name
            }
            lists.synchronizeTitleAndSelectedItem()
            lists.toolTip = name
            lists.invalidateIntrinsicContentSize()
            window?.toolbar?.items.first?.label = name
            window?.title = name
            window?.tab.title = name
        }
        progress.stringValue = editor.progress
        updateSelectionAction()
    }

    private func didEdit() {
        todo?.edited(editor.string)
        updateSummary()
    }

    func windowWillClose(_ notification: Notification) {
        smartAreas.stop()
    }
}

private final class TodoWorkspace: NSView {
    let scroll: NSScrollView
    let smartAreas: TodoSmartAreas

    private let searches = NSScrollView()

    init(scroll: NSScrollView, smartAreas: TodoSmartAreas) {
        self.scroll = scroll
        self.smartAreas = smartAreas
        super.init(frame: scroll.frame)
        addSubview(scroll)
        searches.hasVerticalScroller = true
        searches.scrollerStyle = .overlay
        searches.autohidesScrollers = true
        searches.documentView = smartAreas
        addSubview(searches)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let height = smartAreas.arrange(in: bounds.size)
        searches.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        scroll.frame = NSRect(x: 0, y: height, width: bounds.width, height: max(0, bounds.height - height))
    }
}
