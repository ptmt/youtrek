import AppKit

/// One sheet per selection. Project requests can be superseded, but a submitted
/// issue must finish before the sheet can close or another request can be sent.
@MainActor
final class TodoIssueSheet: NSObject, NSTextFieldDelegate {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 236),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private let accounts: TodoAccounts
    private let defaults: UserDefaults
    private let onCreated: (TodoAccount, IssuePreview) -> Void
    private var projectTask: Task<Void, Never>?
    private var submitting = false
    let accountPicker = NSPopUpButton()
    let projectPicker = NSPopUpButton()
    let summary = NSTextField()
    let status = NSTextField(wrappingLabelWithString: "")
    let createButton = NSButton(title: "Create", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    private var account: TodoAccount? {
        accounts.account(accountPicker.selectedItem?.representedObject as? UUID)
    }
    private var projectID: String? { projectPicker.selectedItem?.representedObject as? String }
    private var title: String { summary.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(accounts: TodoAccounts, title: String, defaults: UserDefaults,
         onCreated: @escaping (TodoAccount, IssuePreview) -> Void) {
        self.accounts = accounts
        self.defaults = defaults
        self.onCreated = onCreated
        super.init()
        panel.title = "Create YouTrack Issue"
        panel.isReleasedWhenClosed = false
        let content = panel.contentView!
        let heading = NSTextField(labelWithString: panel.title)
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        heading.frame = NSRect(x: 20, y: 194, width: 400, height: 22)
        content.addSubview(heading)
        for (index, control) in [summary, accountPicker, projectPicker].enumerated() {
            let name = ["Summary", "Account", "Project"][index]
            let label = NSTextField(labelWithString: name)
            label.textColor = .secondaryLabelColor
            let y = CGFloat(156 - index * 34)
            label.frame = NSRect(x: 20, y: y + 5, width: 74, height: 18)
            control.setAccessibilityLabel(name)
            control.frame = NSRect(x: 98, y: y, width: 322, height: 28)
            content.addSubview(label)
            content.addSubview(control)
        }
        summary.stringValue = title
        summary.usesSingleLineMode = true
        summary.delegate = self
        summary.target = self
        summary.action = #selector(submit)
        panel.initialFirstResponder = summary
        accountPicker.target = self
        accountPicker.action = #selector(loadProjects)
        projectPicker.target = self
        projectPicker.action = #selector(updateButton)
        for account in accounts.all {
            accountPicker.addItem(withTitle: account.label)
            accountPicker.lastItem?.representedObject = account.id
        }
        if let id = accounts.account(accounts.defaultID)?.id {
            accountPicker.selectItem(at: accountPicker.indexOfItem(withRepresentedObject: id))
        }
        status.font = .systemFont(ofSize: 12)
        status.frame = NSRect(x: 20, y: 50, width: 400, height: 34)
        content.addSubview(status)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.action = #selector(cancel)
        createButton.keyEquivalent = "\r"
        createButton.action = #selector(submit)
        for (index, button) in [cancelButton, createButton].enumerated() {
            button.target = self
            button.frame = NSRect(x: 242 + index * 92, y: 14, width: 86, height: 30)
            content.addSubview(button)
        }
    }

    func present(on window: NSWindow) {
        window.beginSheet(panel) { [self] _ in projectTask?.cancel() }
        loadProjects()
    }

    @objc func loadProjects() {
        guard !submitting, let account else { return }
        projectTask?.cancel()
        projectPicker.removeAllItems()
        projectPicker.addItem(withTitle: "Loading projects…")
        projectPicker.isEnabled = false
        message("")
        updateButton()
        projectTask = Task { [weak self] in
            do {
                let projects = try await account.lookup.projects().filter { !$0.isArchived }
                guard let self, !Task.isCancelled else { return }
                projectPicker.removeAllItems()
                guard !projects.isEmpty else {
                    projectPicker.addItem(withTitle: "No active projects")
                    message("Choose another account or check your project access.", error: true)
                    return
                }
                if projects.count > 1 { projectPicker.addItem(withTitle: "Choose a project…") }
                for project in projects {
                    let item = NSMenuItem(title: project.displayName, action: nil, keyEquivalent: "")
                    item.representedObject = project.id
                    projectPicker.menu?.addItem(item)
                }
                let last = defaults.string(forKey: "YouTrek.LastProject." + account.id.uuidString)
                let selected = last.map { projectPicker.indexOfItem(withRepresentedObject: $0) } ?? -1
                projectPicker.selectItem(at: max(0, selected))
                projectPicker.isEnabled = true
                message("The issue ID will replace the selection in your list.")
                updateButton()
            } catch {
                guard let self, !Task.isCancelled else { return }
                projectPicker.removeAllItems()
                projectPicker.addItem(withTitle: "Couldn’t load projects")
                message(error.localizedDescription, error: true)
            }
        }
    }

    private func message(_ text: String, error: Bool = false) {
        status.textColor = error ? .systemRed : .secondaryLabelColor
        status.stringValue = text
        status.toolTip = text
    }

    func controlTextDidChange(_ notification: Notification) { updateButton() }

    @objc private func updateButton() {
        createButton.isEnabled = !submitting && projectID != nil && !title.isEmpty
    }

    @objc func cancel() {
        guard !submitting else { return }
        projectTask?.cancel()
        panel.sheetParent?.endSheet(panel, returnCode: .cancel)
    }

    @objc func submit() {
        guard !submitting, let parent = panel.sheetParent, let account, let projectID, !title.isEmpty else { return }
        setSubmitting(true)
        message("Creating issue…")
        Task { [title] in
            do {
                let issue = try await account.lookup.create(projectID, title)
                defaults.set(projectID, forKey: "YouTrek.LastProject." + account.id.uuidString)
                parent.endSheet(panel, returnCode: .OK)
                onCreated(account, issue)
            } catch {
                setSubmitting(false)
                if case YouTrackAPIError.http(let code, _) = error, (400..<500).contains(code) {
                    message(error.localizedDescription, error: true)
                } else {
                    message("Couldn’t confirm creation. Check YouTrack before retrying to avoid a duplicate.", error: true)
                }
            }
        }
    }

    private func setSubmitting(_ value: Bool) {
        submitting = value
        for control in [summary, accountPicker, projectPicker, cancelButton] { control.isEnabled = !value }
        updateButton()
    }
}
