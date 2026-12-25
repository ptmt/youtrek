import AppKit

extension NSPasteboard.PasteboardType {
    static let todoIssueIDs = NSPasteboard.PasteboardType("com.potomushto.youtrek.issue-ids")
}

/// A list's ordered searches. The original, unnumbered area keeps its existing settings.
final class TodoSmartAreas: NSView {
    private let defaults: UserDefaults
    private var accounts = TodoAccounts()
    private var ownerID: UUID?
    private var key = ""
    private(set) var areas: [TodoSmartArea] = []
    var onChange: (() -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func open(documentKey: String, accountID: UUID?, accounts: TodoAccounts) {
        stop()
        areas.forEach { $0.removeFromSuperview() }
        areas.removeAll()
        self.accounts = accounts
        ownerID = accountID
        key = "YouTrek.SmartArea.\(accountID?.uuidString ?? "local").\(documentKey)"
        let ids = defaults.stringArray(forKey: key + ".order") ?? []
        for id in ids.isEmpty ? [""] : ids { append(id: id) }
        updateControls()
    }

    func setDefaultAccount(_ id: UUID) {
        accounts.defaultID = id
    }

    private func append(id: String) {
        let area = TodoSmartArea(defaults: defaults, id: id)
        areas.append(area)
        addSubview(area)
        area.open(settingsKey: id.isEmpty ? key : key + ".area." + id, accountID: ownerID, accounts: accounts)
        area.onExpansionChange = { [weak self, weak area] in
            self?.onChange?()
            if let area, area.isExpanded { area.scrollToVisible(area.bounds) }
        }
        area.onAdd = { [weak self] in self?.addArea() }
        area.onRemove = { [weak self, weak area] in
            guard let area else { return }
            self?.removeArea(area)
        }
    }

    func addArea() {
        append(id: UUID().uuidString)
        updateControls()
        areas.last?.toggle()
    }

    func removeArea(_ area: TodoSmartArea) {
        guard areas.count > 1, let index = areas.firstIndex(of: area) else { return }
        area.stop()
        areas.remove(at: index)
        area.removeFromSuperview()
        area.clearSettings()
        updateControls()
    }

    private func updateControls() {
        defaults.set(areas.map(\.id), forKey: key + ".order")
        for area in areas { area.showRemoveButton(areas.count > 1) }
        onChange?()
    }

    func stop() { areas.forEach { $0.stop() } }

    // Leave room to edit tasks even when several searches are expanded.
    func arrange(in size: NSSize) -> CGFloat {
        let expanded = areas.filter(\.isExpanded).count
        let collapsedHeight = CGFloat(areas.count - expanded) * 40
        let preferred = min(300, max(130, (size.height * 0.4).rounded()))
        let limit = max(130, floor(size.height * 0.58))
        let available = (limit - collapsedHeight) / CGFloat(max(1, expanded))
        let rowHeight = areas.count == 1 ? preferred : min(preferred, max(158, floor(available)))
        let total = collapsedHeight + CGFloat(expanded) * rowHeight
        setFrameSize(NSSize(width: size.width, height: total))
        var y: CGFloat = 0
        for area in areas {
            let height = area.isExpanded ? rowHeight : 40
            area.frame = NSRect(x: 0, y: y, width: size.width, height: height)
            y += height
        }
        return min(total, limit)
    }
}

/// A read-only YouTrack query, independent of the working document and its undo manager.
final class TodoSmartArea: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private var accounts = TodoAccounts()
    let id: String
    let accountPicker = NSPopUpButton()
    private let add = NSButton()
    private let remove = NSButton()
    var onAdd: (() -> Void)?
    var onRemove: (() -> Void)?
    private var ownerID: UUID?
    private var source: TodoAccount? { accounts.account(accountPicker.selectedItem?.representedObject as? UUID) }
    private var search: TodoIssueLookup.Search? { source?.lookup.search }
    private var queryKey: String {
        guard let id = source?.id, id != ownerID else { return settingsKey }
        return settingsKey + ".query." + id.uuidString
    }
    private let defaults: UserDefaults
    private let interval: Duration
    private var settingsKey = ""
    private var query = ""
    private var refreshTask: Task<Void, Never>?
    private let separator = NSBox()
    private let disclosure = NSButton(title: "Smart Area", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private var updatedAt: String?
    private let refresh = NSButton()
    private let copyIDs = NSButton(title: "Copy IDs", target: nil, action: nil)
    private let scroll = NSScrollView()
    private let message = NSTextField(wrappingLabelWithString: "")
    let field = NSSearchField()
    let table = SmartIssueTable()
    private(set) var isExpanded = false
    var onExpansionChange: (() -> Void)?

    init(defaults: UserDefaults = .standard, interval: Duration = .seconds(60), id: String = "") {
        self.id = id
        self.defaults = defaults
        self.interval = interval
        super.init(frame: .zero)
        separator.boxType = .separator
        disclosure.isBordered = false
        disclosure.font = .systemFont(ofSize: 13, weight: .semibold)
        disclosure.imagePosition = .imageLeading
        disclosure.target = self
        disclosure.action = #selector(toggle)
        disclosure.isEnabled = false
        for (button, symbol, label, action) in [
            (add, "plus", "Add Smart Area", #selector(addArea)),
            (remove, "minus", "Remove Smart Area", #selector(removeArea))
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.isBordered = false
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.target = self
            button.action = action
        }
        remove.isHidden = true
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        accountPicker.setAccessibilityLabel("Smart Area account")
        accountPicker.target = self
        accountPicker.action = #selector(selectAccount)
        accountPicker.cell?.lineBreakMode = .byTruncatingTail
        field.placeholderString = "project: ABC #Unresolved"
        field.setAccessibilityLabel("YouTrack query")
        field.sendsWholeSearchString = true
        field.delegate = self
        field.target = self
        field.action = #selector(applyQuery)
        refresh.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh issues")
        refresh.isBordered = false
        refresh.target = self
        refresh.action = #selector(applyQuery)
        refresh.toolTip = "Run YouTrack query (Return)"
        copyIDs.controlSize = .small
        copyIDs.bezelStyle = .rounded
        copyIDs.target = table
        copyIDs.action = #selector(SmartIssueTable.copy(_:))
        copyIDs.toolTip = "Copy selected issue IDs (⌘C)"
        copyIDs.isEnabled = false
        message.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 13)
        message.alignment = .center

        table.headerView = nil
        table.style = .fullWidth
        table.rowHeight = 28
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.setAccessibilityLabel("YouTrack results")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("issue"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = table
        for view in [separator, disclosure, status, add, remove, accountPicker, field, refresh, copyIDs, scroll, message] { addSubview(view) }
        updateHeader()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { refreshTask?.cancel() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let inset: CGFloat = bounds.width < 500 ? 16 : 36
        let right = bounds.width - inset
        separator.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
        disclosure.frame = NSRect(x: inset - 2, y: 7, width: 106, height: 26)
        add.frame = NSRect(x: right - 22, y: 7, width: 26, height: 26)
        remove.frame = add.frame.offsetBy(dx: -28, dy: 0)
        let buttons = (remove.isHidden ? add : remove).frame.minX - 8
        copyIDs.frame = NSRect(x: buttons - 76, y: 7, width: 76, height: 26)
        let end = copyIDs.isHidden ? buttons : copyIDs.frame.minX - 10
        status.frame = NSRect(x: inset + 114, y: 12, width: max(0, end - inset - 114), height: 17)
        updateResultCount()
        guard isExpanded else { return }
        let pickerWidth = min(145, floor(bounds.width * 0.27))
        accountPicker.frame = NSRect(x: inset - 2, y: 40, width: pickerWidth, height: 28)
        let start = accountPicker.isHidden ? inset : accountPicker.frame.maxX + 8
        field.frame = NSRect(x: start, y: 42, width: max(0, right - start - 36), height: 24)
        refresh.frame = NSRect(x: right - 26, y: 41, width: 26, height: 26)
        let top: CGFloat = search == nil ? 40 : 74
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        let textHeight: CGFloat = 38
        message.frame = NSRect(x: inset, y: scroll.frame.midY - textHeight / 2,
                               width: max(0, right - inset), height: textHeight)
    }

    @objc private func addArea() { onAdd?() }

    @objc private func removeArea() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Remove this Smart Area?"
        alert.informativeText = "This removes its saved searches from this list. Your tasks and YouTrack issues will stay unchanged."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.onRemove?() }
        }
    }

    func showRemoveButton(_ show: Bool) {
        remove.isHidden = !show
        needsLayout = true
    }

    func clearSettings() {
        for suffix in ["", ".source", ".expanded"] { defaults.removeObject(forKey: settingsKey + suffix) }
        let prefix = settingsKey + ".query."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            if UUID(uuidString: String(key.dropFirst(prefix.count))) != nil { defaults.removeObject(forKey: key) }
        }
    }

    func open(settingsKey: String, accountID: UUID?, accounts: TodoAccounts) {
        self.accounts = accounts
        ownerID = accountID
        self.settingsKey = settingsKey
        isExpanded = defaults.bool(forKey: settingsKey + ".expanded")
        disclosure.isEnabled = true
        accountPicker.removeAllItems()
        for account in accounts.all {
            accountPicker.addItem(withTitle: account.alias)
            accountPicker.lastItem?.representedObject = account.id
            accountPicker.lastItem?.toolTip = account.label
        }
        let saved = defaults.string(forKey: settingsKey + ".source").flatMap(UUID.init(uuidString:))
        let id = accounts.account(saved)?.id ?? accounts.account(accounts.defaultID)?.id ?? accounts.all.first?.id
        if let id {
            accountPicker.selectItem(at: accountPicker.indexOfItem(withRepresentedObject: id))
            if saved == nil { defaults.set(id.uuidString, forKey: settingsKey + ".source") }
        }
        loadSource()
    }

    @objc func selectAccount() {
        defaults.set(source?.id.uuidString, forKey: settingsKey + ".source")
        loadSource()
    }

    private func loadSource() {
        stop()
        accountPicker.toolTip = source?.label
        table.accountAlias = accounts.all.count > 1 ? source?.alias : nil
        query = defaults.string(forKey: queryKey) ?? ""
        field.stringValue = query
        table.replaceResults([])
        updateHeader()
        restart()
    }

    @objc func toggle() {
        isExpanded.toggle()
        if !isExpanded { field.stringValue = query }
        defaults.set(isExpanded, forKey: settingsKey + ".expanded")
        updateHeader()
        restart()
        onExpansionChange?()
        if isExpanded, search != nil, query.isEmpty { window?.makeFirstResponder(field) }
    }

    private func updateHeader() {
        let symbol = isExpanded ? "chevron.down" : "chevron.right"
        disclosure.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        disclosure.setAccessibilityExpanded(isExpanded)
        disclosure.toolTip = isExpanded ? "Hide YouTrack issues" : "Show YouTrack issues"
        accountPicker.isHidden = !isExpanded || accounts.all.count < 2
        copyIDs.isHidden = !isExpanded || search == nil
        refresh.isHidden = copyIDs.isHidden
        field.isHidden = copyIDs.isHidden
        scroll.isHidden = !isExpanded || search == nil
        message.isHidden = !isExpanded
        needsLayout = true
    }

    func controlTextDidChange(_ notification: Notification) {
        guard field.stringValue != query else {
            if refreshTask == nil { restart() }
            return
        }
        stop()
        status.stringValue = "Press Return to search"
        status.toolTip = nil
    }

    @objc func applyQuery() {
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.stringValue = value
        if value != query {
            query = value
            defaults.set(query, forKey: queryKey)
            table.replaceResults([])
        }
        restart()
    }

    func stop() {
        updatedAt = nil
        refreshTask?.cancel()
        refreshTask = nil
    }

    private func restart() {
        stop()
        status.toolTip = nil
        status.stringValue = query.isEmpty ? "YouTrack" : query
        if !isExpanded, accounts.all.count > 1, let source {
            status.stringValue = "\(source.alias) · \(status.stringValue)"
        }
        guard isExpanded else { return }
        guard let search else {
            showMessage("Choose YouTrack → Add Account… to connect a server.")
            return
        }
        guard !query.isEmpty else {
            showMessage("Enter a YouTrack query above and press Return.\nSelect issues and copy their IDs with ⌘C.")
            return
        }
        refreshTask = Task { [weak self, query, interval] in
            while !Task.isCancelled {
                self?.updatedAt = nil
                self?.status.stringValue = "Updating…"
                self?.showMessage("Loading issues…")
                do {
                    let issues = try await search(query)
                    guard !Task.isCancelled else { return }
                    self?.showResults(issues)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.showError(error)
                }
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
    }

    private func showMessage(_ text: String) {
        message.stringValue = text
        message.isHidden = !table.issues.isEmpty
    }

    private func showResults(_ issues: [IssuePreview]) {
        table.replaceResults(issues)
        updatedAt = Date.now.formatted(date: .omitted, time: .shortened)
        updateResultCount()
        showMessage("No matching issues")
    }

    private func updateResultCount() {
        guard let updatedAt else { return }
        let count = table.issues.count == 1 ? "1 issue" : "\(table.issues.count) issues"
        let full = "\(count) · Updated \(updatedAt)"
        status.stringValue = status.frame.width < 175 ? count : full
        status.toolTip = "\(full) · Refreshes every minute"
    }

    private func showError(_ error: Error) {
        status.stringValue = table.issues.isEmpty ? "Refresh failed" : "Showing previous results"
        status.toolTip = error.localizedDescription
        switch error {
        case YouTrackAPIError.http(400, _):
            showMessage("YouTrack couldn’t run this query. Check the search terms and press Return.")
        case YouTrackAPIError.missingAccessToken, YouTrackAPIError.http(401, _):
            showMessage("Reconnect your account using YouTrack → Add Account…")
        default:
            showMessage("Couldn’t load issues. Retrying in a minute.")
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { table.issues.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("SmartIssueCell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? SmartIssueCell ?? SmartIssueCell()
        cell.identifier = identifier
        cell.display(table.issues[row])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        copyIDs.isEnabled = table.numberOfSelectedRows > 0
    }
}

final class SmartIssueTable: NSTableView {
    var accountAlias: String?
    private(set) var issues: [IssuePreview] = []

    private var selectedIDs: [String] {
        selectedRowIndexes.compactMap { issues.indices.contains($0) ? issues[$0].readableID : nil }
    }

    func replaceResults(_ results: [IssuePreview]) {
        guard issues != results else { return }
        let selected = Set(selectedIDs)
        issues = results
        reloadData()
        let rows = IndexSet(results.indices.filter { selected.contains(results[$0].readableID) })
        selectRowIndexes(rows, byExtendingSelection: false)
    }

    @objc func copy(_ sender: Any?) { writeSelection(to: .general) }

    func writeSelection(to pasteboard: NSPasteboard) {
        let ids = selectedIDs
        guard !ids.isEmpty else { return }
        pasteboard.declareTypes([.string, .todoIssueIDs], owner: nil)
        let text = ids.joined(separator: "\n")
        pasteboard.setString(text, forType: .string)
        let prefix = accountAlias.map { $0 + ":" } ?? ""
        pasteboard.setString(ids.map { prefix + $0 }.joined(separator: "\n"), forType: .todoIssueIDs)
    }
}

private final class SmartIssueCell: NSTableCellView {
    private let key = NSTextField(labelWithString: "")
    private let title = NSTextField(labelWithString: "")
    private let state = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        key.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        title.font = .systemFont(ofSize: 13)
        state.font = .systemFont(ofSize: 12)
        state.alignment = .right
        for label in [key, title, state] {
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ issue: IssuePreview) {
        key.stringValue = issue.readableID
        title.stringValue = issue.title
        state.stringValue = issue.status
        toolTip = "\(issue.readableID) · \(issue.title) · \(issue.status)"
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColors() }
    }

    private func updateColors() {
        key.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .linkColor
        title.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
        state.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = bounds.width < 500 ? 16 : 36
        let y = (bounds.midY - 8).rounded()
        let keyWidth = min(110, floor(bounds.width * 0.22))
        let stateWidth = min(132, floor(bounds.width * 0.23))
        key.frame = NSRect(x: inset, y: y, width: keyWidth, height: 16)
        state.frame = NSRect(x: bounds.width - inset - stateWidth, y: y, width: stateWidth, height: 16)
        title.frame = NSRect(x: key.frame.maxX + 6, y: y, width: max(0, state.frame.minX - key.frame.maxX - 14), height: 16)
    }
}
