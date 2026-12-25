import AppKit

@main
@MainActor
final class YouTrek: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let library = TodoDocumentController.instance
    private var openingFiles = false

    #if DEBUG && !SWIFT_PACKAGE
    private static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    #else
    private static let isTesting = false
    #endif

    static func main() async {
        // Finder and Xcode can supply launch arguments for the app itself.
        if !isTesting, let argument = CommandLine.arguments.dropFirst().first,
           !["-psn_", "-NS", "-Apple"].contains(where: argument.hasPrefix) {
            await CLIEntrypoint.runAndExit(arguments: CommandLine.arguments)
        }

        let delegate = YouTrek()
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !Self.isTesting else { return }
        reloadAccounts()
        installMenus()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL {
            openingFiles = true
            library.openDocument(withContentsOf: url, display: true) { _, _, error in
                if let error { application.presentError(error) }
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isTesting else { return }
        NSApp.activate(ignoringOtherApps: true)
        if !openingFiles, library.documents.isEmpty { library.showList() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !Self.isTesting }

    func applicationWillTerminate(_ notification: Notification) {
        AppConfigurationStore.drainPendingSyncedMetadataWrites()
    }

    private var currentList: TodoWindowController? {
        NSApp.mainWindow?.windowController as? TodoWindowController
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "Create Issue from Selection…", action: #selector(TodoTextView.createIssue(_:)),
                     keyEquivalent: "i").keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        if !library.accounts.all.isEmpty {
            menu.addItem(.sectionHeader(title: "Default for This List"))
            for account in library.accounts.all {
                let item = menu.addItem(withTitle: account.label, action: #selector(selectAccount(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = account.id
                item.state = account.id == currentList?.defaultAccountID ? .on : .off
                item.toolTip = "Type \(account.alias):YT-42 to use this account explicitly."
            }
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Add Account…", action: #selector(addAccount), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Reload Accounts", action: #selector(reloadAccounts), keyEquivalent: "").target = self
    }

    @objc private func selectAccount(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        currentList?.setDefaultAccount(id)
    }

    @objc private func reloadAccounts() {
        library.loadAccounts(from: AppConfigurationStore())
    }

    @objc private func addAccount() {
        let prompt = NSAlert()
        prompt.messageText = "Add a YouTrack account"
        prompt.informativeText = "Use a permanent token from your YouTrack profile. The short name lets you type work:YT-42 in any list."
        let address = NSTextField()
        address.placeholderString = "https://work.youtrack.cloud"
        address.setAccessibilityLabel("YouTrack server URL")
        let token = NSSecureTextField()
        token.placeholderString = "Permanent token"
        token.setAccessibilityLabel("Permanent token")
        let alias = NSTextField()
        alias.placeholderString = "Short name (optional)"
        alias.setAccessibilityLabel("Short name")
        let form = NSStackView(views: [address, token, alias])
        form.orientation = .vertical
        form.alignment = .leading
        for field in [address, token, alias] { field.widthAnchor.constraint(equalToConstant: 330).isActive = true }
        form.spacing = 8
        form.frame = NSRect(x: 0, y: 0, width: 330, height: 88)
        prompt.accessoryView = form
        prompt.window.initialFirstResponder = address
        prompt.addButton(withTitle: "Connect")
        prompt.addButton(withTitle: "Cancel")
        guard prompt.runModal() == .alertFirstButtonReturn else { return }

        let name = alias.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let secret = token.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        token.stringValue = ""
        guard let url = URL(string: address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, !secret.isEmpty,
              name.isEmpty || TodoAccount.isValidAlias(name) else {
            showAccountMessage("Check the server URL, token and short name.",
                               detail: "Use a server URL and a permanent token. Short names can contain letters, numbers, underscores and hyphens.")
            return
        }
        Task {
            let configuration = AppConfigurationStore()
            do {
                let stored = try await configuration.connectAccount(url: url, token: secret, activate: false)
                let prefix = TodoAccount.alias(for: stored, defaults: library.defaults, preferred: name.isEmpty ? nil : name)
                library.loadAccounts(from: configuration)
                showAccountMessage("Connected to \(stored.subtitle ?? stored.displayTitle)",
                                   detail: "Type \(prefix):YT-42 to reference an issue, or choose \(prefix) in Smart Area.")
            } catch {
                showAccountMessage("Couldn’t connect to YouTrack", detail: error.localizedDescription)
            }
        }
    }

    private func showAccountMessage(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    private func installMenus() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = bar.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }

        let app = menu("YouTrek")
        app.addItem(withTitle: "About YouTrek", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide YouTrek", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit YouTrek", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = menu("File")
        file.addItem(withTitle: "New List", action: #selector(NSDocumentController.newDocument(_:)), keyEquivalent: "n").target = library
        file.addItem(withTitle: "New Tab", action: #selector(NSResponder.newWindowForTab(_:)), keyEquivalent: "t")
        file.addItem(withTitle: "Open…", action: #selector(NSDocumentController.openDocument(_:)), keyEquivalent: "o").target = library
        file.addItem(withTitle: "Save", action: #selector(NSDocument.save(_:)), keyEquivalent: "s")
        file.addItem(withTitle: "Save a Copy…", action: #selector(NSDocument.saveTo(_:)), keyEquivalent: "S")
        file.addItem(.separator())
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = menu("Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let find = edit.addItem(withTitle: "Find…", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "f")
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        edit.addItem(.separator())
        edit.addItem(withTitle: "Toggle Task", action: #selector(TodoTextView.toggleTask(_:)), keyEquivalent: "\r")
        edit.addItem(withTitle: "Add Task", action: #selector(TodoTextView.addTask(_:)), keyEquivalent: "\r")
            .keyEquivalentModifierMask = [.command, .shift]

        let accounts = menu("YouTrack")
        accounts.delegate = self
        menuNeedsUpdate(accounts)

        let window = menu("Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Show Tab Bar", action: #selector(NSWindow.toggleTabBar(_:)), keyEquivalent: "")
        window.addItem(withTitle: "Show Previous Tab", action: #selector(NSWindow.selectPreviousTab(_:)), keyEquivalent: "{")
        window.addItem(withTitle: "Show Next Tab", action: #selector(NSWindow.selectNextTab(_:)), keyEquivalent: "}")
        window.addItem(withTitle: "Move Tab to New Window", action: #selector(NSWindow.moveTabToNewWindow(_:)), keyEquivalent: "")
        window.addItem(withTitle: "Merge All Windows", action: #selector(NSWindow.mergeAllWindows(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window
        NSApp.mainMenu = bar
    }
}
