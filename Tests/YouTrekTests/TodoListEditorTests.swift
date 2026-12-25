import AppKit
import XCTest
@testable import YouTrek

@MainActor
final class TodoListEditorTests: XCTestCase {
    override func setUp() async throws {
        // Match app launch order before AppKit creates its default shared controller.
        _ = TodoDocumentController.instance
        _ = NSApplication.shared
    }

    private func testAccounts(_ lookup: TodoIssueLookup, id: UUID = UUID()) -> TodoAccounts {
        let account = TodoAccount(id: id, alias: "test", label: "Test", baseURL: URL(string: "https://example.test/yt/api")!,
                                  lookup: lookup)
        return TodoAccounts(all: [account], defaultID: account.id)
    }

    private func testAccount(_ alias: String, host: String? = nil) -> TodoAccount {
        let issue = IssuePreview(readableID: "YT-42", title: alias == "work" ? "Release checklist" : "Organize photos",
                                 status: alias == "work" ? "In Progress" : "Open")
        let lookup = TodoIssueLookup(search: { text in
            XCTAssertEqual(text, "project: " + alias)
            return [issue]
        }, fetch: { id in
            XCTAssertEqual(id, issue.readableID)
            return issue
        })
        return TodoAccount(id: UUID(), alias: alias, label: alias, baseURL: URL(string: "https://\(host ?? alias).test/yt/api")!,
                           lookup: lookup)
    }

    func testAppKitMixedIssueReferencesKeepAccountsSeparate() async throws {
        let work = testAccount("work")
        let home = testAccount("home")
        let accounts = TodoAccounts(all: [work, home], defaultID: work.id)
        let view = TodoTextView(frame: NSRect(x: 0, y: 0, width: 720, height: 360))
        view.configure()
        view.setAccounts(accounts)
        let text = """
        - [ ] 🧭 YT-42
        - [ ] work:YT-42 and home:YT-42
        - [ ] https://home.test/yt/issue/YT-42/Some-title
        - [ ] missing:YT-90 https://foreign.test/issue/YT-91 https://home.test/other/issue/YT-92
        """
        view.display(text)
        let previews = try await waitForPreviews(4, in: view)
        XCTAssertEqual(previews.filter { $0.accessibilityLabel() == "work:YT-42, Release checklist, In Progress" }.count, 2)
        XCTAssertEqual(previews.filter { $0.accessibilityLabel() == "home:YT-42, Organize photos, Open" }.count, 2)
        func link(_ part: String) -> String? {
            let at = (text as NSString).range(of: part).location
            return (view.textStorage?.attribute(.link, at: at, effectiveRange: nil) as? URL)?.absoluteString
        }
        XCTAssertEqual(link("YT-42"), "https://work.test/yt/issue/YT-42")
        XCTAssertEqual(link("home:YT-42"), "https://home.test/yt/issue/YT-42")
        XCTAssertEqual(link("https://home.test/yt/"), link("home:YT-42"))
        for id in ["YT-90", "YT-91", "YT-92"] { XCTAssertNil(link(id)) }
        XCTAssertEqual(view.string, text)
    }

    func testVerifiedTokensAreScopedToServerAndUser() throws {
        let api = try XCTUnwrap(URL(string: "https://work.test/yt/api"))
        let accounts = [
            StoredAccount(baseURL: "https://work.test/other/api", userID: "2"),
            StoredAccount(baseURL: api.absoluteString, userID: "2", authMethod: .oauth),
            StoredAccount(baseURL: api.absoluteString, login: "bob", userID: "1"),
            StoredAccount(baseURL: "https://work.test/yt/", login: "bob", userID: "2"),
            StoredAccount(baseURL: api.absoluteString)
        ]
        func index(_ userID: String, tokenMatches: Bool = false) -> Int? {
            AppConfigurationStore.verifiedAccountIndex(in: accounts, baseURL: api, userID: userID, login: "bob") {
                tokenMatches && $0 == accounts[4].id
            }
        }
        XCTAssertEqual(index("1"), 2)
        XCTAssertEqual(index("2"), 3)
        XCTAssertNil(index("3"))
        XCTAssertEqual(index("3", tokenMatches: true), 4)
    }

    func testAccountAliasesAndAmbiguousLinks() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = StoredAccount(baseURL: "https://work.test/api", login: "alice")
        let second = StoredAccount(baseURL: first.baseURL, login: "bob")
        XCTAssertEqual(TodoAccount.alias(for: first, defaults: defaults), "work")
        XCTAssertEqual(TodoAccount.alias(for: second, defaults: defaults), "work-2")
        XCTAssertEqual(TodoAccount.alias(for: first, defaults: defaults), "work")
        let work = testAccount("work")
        let other = testAccount("work-2", host: "work")
        var accounts = TodoAccounts(all: [work, other], defaultID: other.id)
        let text = "work:YT-42 WORK-2:YT-42 https://work.test/yt/issue/YT-42 YT-42"
        XCTAssertEqual(accounts.matches(in: text).map(\.reference.accountID), [work.id, other.id, other.id, other.id])
        accounts.defaultID = nil
        XCTAssertEqual(accounts.matches(in: text).map(\.reference.accountID), [work.id, other.id])
    }

    func testAppKitSmartAreaPastesBothAccountsAndRemembersSourceIndependentlyOfDefault() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let work = testAccount("work")
        let home = testAccount("home")
        let store = TodoListMarkdownStore(accountID: work.id, baseDirectory: folder)
        let other = TodoListMarkdownStore(accountID: home.id, baseDirectory: folder)
        let list = try await store.createDocument(named: "Today", body: "- [ ] YT-42\n- [ ] ")
        let second = try await other.createDocument(named: "Weekend")
        let library = TodoDocumentController.instance
        library.configure(store: store, accounts: TodoAccounts(all: [work, home], defaultID: work.id),
                          additionalStores: [other], defaults: defaults)
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            library.documents.forEach { $0.close() }
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let controller = try await library.openList(id: list.id)
        let window = try XCTUnwrap(controller.window)
        let area = try XCTUnwrap(controller.smartAreas.areas.first)
        let editor = controller.editor
        let document = try XCTUnwrap(controller.document as? TodoDocument)
        XCTAssertEqual(library.sections.count, 2)
        XCTAssertEqual(controller.defaultAccountID, work.id)
        area.toggle()
        XCTAssertFalse(area.accountPicker.isHidden)
        for (index, alias) in ["work", "home"].enumerated() {
            area.accountPicker.selectItem(at: index)
            area.selectAccount()
            XCTAssertTrue(area.field.stringValue.isEmpty)
            XCTAssertTrue(area.table.issues.isEmpty)
            area.field.stringValue = "project: " + alias
            area.applyQuery()
            try await waitUntil { area.table.issues.count == 1 }
            area.table.selectRowIndexes([0], byExtendingSelection: false)
            area.table.writeSelection(to: pasteboard)
            XCTAssertEqual(pasteboard.string(forType: .string), "YT-42")
            window.makeFirstResponder(editor)
            if index > 0 { editor.insertNewline(nil) }
            XCTAssertTrue(editor.readSelection(from: pasteboard))
        }
        let expected = "# Today\n\n- [ ] YT-42\n- [ ] work:YT-42\n- [ ] home:YT-42"
        XCTAssertEqual(editor.string, expected)
        let before = try await waitForPreviews(3, in: editor)
        XCTAssertEqual(before.filter { $0.reference.accountID == work.id }.count, 2)
        XCTAssertEqual(before.filter { $0.prefix == .account }.map(\.reference.accountID), [work.id])
        area.accountPicker.selectItem(at: 0)
        area.selectAccount()
        XCTAssertEqual(area.field.stringValue, "project: work")
        try await waitUntil { area.table.issues.first?.title == "Release checklist" }
        try await document.autosave(withImplicitCancellability: false)
        let selection = editor.selectedRange()
        controller.setDefaultAccount(home.id)
        let after = try await waitForPreviews(3, in: editor)
        XCTAssertEqual(after.filter { $0.reference.accountID == work.id }.count, 1)
        XCTAssertEqual(after.filter { $0.prefix == .account }.map(\.reference.accountID), [home.id])
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertFalse(document.hasUnautosavedChanges)
        let saved = try await store.loadMarkdown(id: list.id)
        XCTAssertEqual(saved, expected)
        document.close()
        let reopened = try await library.openList(id: list.id)
        XCTAssertEqual(reopened.defaultAccountID, home.id)
        XCTAssertEqual(reopened.smartAreas.areas[0].accountPicker.titleOfSelectedItem, "work")
        XCTAssertEqual(reopened.smartAreas.areas[0].field.stringValue, "project: work")
        XCTAssertEqual(reopened.editor.string, expected)
        let weekend = try await library.openList(id: second.id, source: other)
        XCTAssertEqual(weekend.defaultAccountID, home.id)
        XCTAssertTrue(weekend.smartAreas.areas[0].field.stringValue.isEmpty)
    }

    func testAppKitIndependentSmartAreasRestoreLegacySearchAndRemoveOnlyOneArea() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let lookup = TodoIssueLookup(search: { text in
            XCTAssertTrue(["project: work", "assigned to: me"].contains(text))
            let title = text == "project: work" ? "Release checklist" : "Check builds"
            return [IssuePreview(readableID: "YT-42", title: title, status: "Open")]
        }, fetch: { _ in nil })
        let work = TodoAccount(id: UUID(), alias: "work", label: "Work",
                               baseURL: URL(string: "https://work.test/api")!, lookup: lookup)
        let home = testAccount("home")
        let store = TodoListMarkdownStore(accountID: work.id, baseDirectory: folder)
        let list = try await store.createDocument(named: "Today", body: "- [ ] Review changes\n- [ ] Plan trip")
        let legacy = "YouTrek.SmartArea.\(work.id.uuidString).\(list.id.uuidString)"
        defaults.set("project: work", forKey: legacy)
        defaults.set(true, forKey: legacy + ".expanded")
        let library = TodoDocumentController.instance
        library.configure(store: store, accounts: TodoAccounts(all: [work, home], defaultID: work.id), defaults: defaults)
        defer {
            library.documents.forEach { $0.close() }
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let controller = try await library.openList(id: list.id)
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 720, height: 600))
        let original = controller.editor.string
        let stack = controller.smartAreas
        let first = try XCTUnwrap(stack.areas.first)
        XCTAssertTrue(first.isExpanded)
        let plus = try XCTUnwrap(first.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "Add Smart Area" })
        plus.performClick(nil)
        XCTAssertEqual(stack.areas.count, 2)
        let second = try XCTUnwrap(stack.areas.last)
        XCTAssertTrue(second.isExpanded)
        XCTAssertTrue(second.field.stringValue.isEmpty)
        second.accountPicker.selectItem(at: 1)
        second.selectAccount()
        second.field.stringValue = "project: home"
        second.applyQuery()
        try await waitUntil { first.table.issues.first?.title == "Release checklist" && second.table.issues.first?.title == "Organize photos" }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(first.frame.intersects(second.frame))
        XCTAssertTrue(stack.visibleRect.contains(first.frame))
        XCTAssertTrue(stack.visibleRect.contains(second.frame))
        XCTAssertGreaterThanOrEqual(second.table.visibleRect.height, second.table.rowHeight * 2)
        first.toggle()
        XCTAssertTrue(second.isExpanded)
        XCTAssertEqual(first.field.stringValue, "project: work")
        stack.addArea()
        let third = try XCTUnwrap(stack.areas.last)
        XCTAssertTrue(third.field.stringValue.isEmpty)
        XCTAssertEqual(third.accountPicker.titleOfSelectedItem, "work")
        third.field.stringValue = "assigned to: me"
        third.applyQuery()
        try await waitUntil { third.table.issues.first?.title == "Check builds" }
        window.setContentSize(NSSize(width: 380, height: 240))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(stack.bounds.height, stack.visibleRect.height)
        third.scrollToVisible(third.bounds)
        XCTAssertTrue(third.visibleRect.height > 100)
        XCTAssertEqual(controller.editor.string, original)
        XCTAssertFalse(window.isDocumentEdited)
        let document = try XCTUnwrap(controller.document as? TodoDocument)
        document.close()
        let reopened = try await library.openList(id: list.id)
        let restored = reopened.smartAreas
        XCTAssertEqual(restored.areas.map(\.isExpanded), [false, true, true])
        XCTAssertEqual(restored.areas.map { $0.field.stringValue }, ["project: work", "project: home", "assigned to: me"])
        XCTAssertEqual(restored.areas.map { $0.accountPicker.titleOfSelectedItem }, ["work", "home", "work"])
        restored.removeArea(try XCTUnwrap(restored.areas.first))
        reopened.reloadAccounts()
        XCTAssertEqual(restored.areas.map { $0.field.stringValue }, ["project: home", "assigned to: me"])
        XCTAssertNil(defaults.string(forKey: legacy))
        XCTAssertEqual(reopened.editor.string, original)
    }

    func testAppKitCreateIssueFromSelectionRoutesToChosenProjectAndUndoesLocally() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let work = testAccount("work")
        let project = IssueProject(id: "0-7", name: "Personal", shortName: "YT", isArchived: false)
        let archived = IssueProject(id: "0-9", name: "Unused", shortName: "OLD", isArchived: true)
        let title = "think about something else"
        let issue = IssuePreview(readableID: "YT-42", title: title, status: "Open")
        let lookup = TodoIssueLookup(projects: { [archived, project] }, create: { projectID, summary in
            XCTAssertEqual(projectID, project.id)
            XCTAssertEqual(summary, title)
            return issue
        }, fetch: { _ in issue })
        let home = TodoAccount(id: UUID(), alias: "home", label: "home · Alex · home.test",
                               baseURL: URL(string: "https://home.test/api")!, lookup: lookup)
        let store = TodoListMarkdownStore(accountID: work.id, baseDirectory: folder)
        let list = try await store.createDocument(named: "Today", body: "## then\n- [ ] 🧭 \(title) tomorrow\n- [ ] Next")
        let library = TodoDocumentController.instance
        library.configure(store: store, accounts: TodoAccounts(all: [work, home], defaultID: work.id), defaults: defaults)
        defer {
            library.documents.forEach { $0.close() }
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let controller = try await library.openList(id: list.id)
        let window = try XCTUnwrap(controller.window)
        let editor = controller.editor
        let original = editor.string
        let menu = NSMenuItem(title: "Create", action: #selector(TodoTextView.createIssue(_:)), keyEquivalent: "")
        XCTAssertFalse(editor.validateMenuItem(menu))
        editor.setSelectedRange((original as NSString).range(of: title + " "))
        XCTAssertTrue(editor.validateMenuItem(menu))
        let create = try XCTUnwrap(window.toolbar?.items.first { $0.label == "Create Issue…" }?.view as? NSButton)
        XCTAssertTrue(create.isEnabled)
        create.performClick(nil)
        let sheet = try XCTUnwrap(editor.issueSheet)
        XCTAssertEqual(sheet.summary.stringValue, title)
        XCTAssertEqual(sheet.accountPicker.titleOfSelectedItem, work.label)
        sheet.accountPicker.selectItem(at: 1)
        sheet.loadProjects()
        try await waitUntil { sheet.createButton.isEnabled }
        XCTAssertEqual(sheet.projectPicker.itemTitles, [project.displayName])
        XCTAssertEqual(editor.string, original)
        sheet.createButton.performClick(nil)
        try await waitUntil { window.attachedSheet == nil && editor.string != original }
        let updated = original.replacingOccurrences(of: title, with: "home:YT-42")
        XCTAssertEqual(editor.string, updated)
        let previews = try await waitForPreviews(1, in: editor)
        XCTAssertEqual(previews.first?.reference.accountID, home.id)
        XCTAssertEqual(previews.first?.issue, issue)
        let document = try XCTUnwrap(controller.document as? TodoDocument)
        try await document.autosave(withImplicitCancellability: false)
        let saved = try await store.loadMarkdown(id: list.id)
        XCTAssertEqual(saved, updated)
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, original)
        editor.undoManager?.redo()
        XCTAssertEqual(editor.string, updated)
    }

    func testAppKitIssueCreationFailureAndCancelPreserveSelection() async throws {
        let editor = TodoTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let window = NSWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        editor.configure()
        let project = IssueProject(id: "0-7", name: "Work", shortName: "YT", isArchived: false)
        let lookup = TodoIssueLookup(projects: { [project] }, create: { _, _ in
            throw YouTrackAPIError.http(statusCode: 403, body: "Forbidden")
        }, fetch: { _ in nil })
        editor.setAccounts(testAccounts(lookup))
        let original = "- [x] Keep this task\n- [ ] Second"
        editor.display(original)
        editor.selectAll(nil)
        XCTAssertFalse(editor.canCreateIssue)
        let selection = (original as NSString).range(of: "- [x] Keep this task\n")
        editor.setSelectedRange(selection)
        editor.createIssue(nil)
        let sheet = try XCTUnwrap(editor.issueSheet)
        XCTAssertEqual(sheet.summary.stringValue, "Keep this task")
        try await waitUntil { sheet.createButton.isEnabled }
        sheet.submit()
        try await waitUntil { sheet.status.stringValue.contains("Forbidden") }
        XCTAssertEqual(editor.string, original)
        XCTAssertTrue(sheet.createButton.isEnabled)
        sheet.cancel()
        try await waitUntil { window.attachedSheet == nil }
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertFalse(editor.undoManager?.canUndo ?? false)
    }

    func testAppKitSmartAreaCopiesIssuesAndRestoresEachListsQuery() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let owner = UUID()
        let store = TodoListMarkdownStore(accountID: owner, baseDirectory: folder)
        let query = "project: YT #Unresolved"
        let results = [
            IssuePreview(readableID: "YT-123", title: "Keep keyboard focus on the active task", status: "In Progress"),
            IssuePreview(readableID: "YT-98", title: "Update release notes", status: "Open"),
            IssuePreview(readableID: "YT-44", title: "Review project permissions", status: "In Review"),
            IssuePreview(readableID: "YT-82", title: "Improve navigation on smaller screens", status: "Blocked")
        ]
        let lookup = TodoIssueLookup(search: { text in
            XCTAssertEqual(text, query)
            return results
        }, fetch: { id in results.first { $0.readableID == id } })
        let library = TodoDocumentController.instance
        library.configure(store: store, accounts: testAccounts(lookup, id: owner), defaults: defaults)
        let controller = try await library.openList()
        let window = try XCTUnwrap(controller.window)
        defer { library.documents.forEach { $0.close() } }
        let documents = try await store.listDocuments()
        let originalID = try XCTUnwrap(documents.first?.id)
        let area = try XCTUnwrap(controller.smartAreas.areas.first)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 720, height: 600))
        let originalSize = window.frame.size
        let editor = controller.editor
        let original = editor.string
        XCTAssertFalse(area.isExpanded)
        area.toggle()
        area.field.stringValue = query
        XCTAssertTrue(area.field.sendAction(area.field.action, to: area.field.target))
        try await waitUntil { area.table.issues == results }
        XCTAssertEqual(editor.string, original)
        XCTAssertFalse(window.isDocumentEdited)
        let table = area.table
        window.makeFirstResponder(table)
        table.selectRowIndexes(IndexSet([0, 2]), byExtendingSelection: false)
        XCTAssertTrue(window.firstResponder === table)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        table.writeSelection(to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "YT-123\nYT-44")
        window.makeFirstResponder(editor)
        XCTAssertTrue(editor.readSelection(from: pasteboard))
        let expected = original + "YT-123\n- [ ] YT-44"
        XCTAssertEqual(editor.string, expected)
        _ = try await waitForPreviews(2, in: editor)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.frame.size, originalSize)
        XCTAssertGreaterThan(area.frame.height, 200)
        window.setContentSize(NSSize(width: 380, height: 240))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(area.table.visibleRect.height, area.table.rowHeight * 2)
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, original)
        editor.undoManager?.redo()
        XCTAssertEqual(editor.string, expected)
        let document = try XCTUnwrap(controller.document as? TodoDocument)
        try await waitUntil { document.hasUnautosavedChanges }
        try await document.autosave(withImplicitCancellability: false)
        let other = try await library.openList(create: true, tabOf: window)
        XCTAssertFalse(other.smartAreas.areas[0].isExpanded)
        XCTAssertTrue(other.smartAreas.areas[0].table.issues.isEmpty)
        XCTAssertTrue(other.smartAreas.areas[0].field.stringValue.isEmpty)
        let saved = try await store.loadMarkdown(id: originalID)
        XCTAssertEqual(saved, expected)
        let restored = try await library.openList(id: originalID)
        XCTAssertTrue(restored === controller)
        XCTAssertTrue(area.isExpanded)
        XCTAssertEqual(area.field.stringValue, query)
        try await waitUntil { area.table.issues == results }
        try await waitUntil { !document.hasUnautosavedChanges }
        XCTAssertEqual(editor.string, expected)
    }

    func testAppKitSmartAreaRefreshPreservesSelectionAndLastSuccessfulResults() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = IssuePreview(readableID: "ABC-1", title: "First", status: "New")
        let second = IssuePreview(readableID: "ABC-2", title: "Second", status: "Open")
        let feed = SmartAreaFeed()
        let lookup = TodoIssueLookup(search: { _ in try await feed.next() }, fetch: { _ in nil })
        let area = TodoSmartArea(defaults: defaults, interval: .milliseconds(50))
        defer { area.stop() }
        area.open(settingsKey: UUID().uuidString, accountID: nil, accounts: testAccounts(lookup))
        area.toggle()
        area.field.stringValue = "project: ABC"
        area.applyQuery()
        await feed.publish([first, second])
        try await waitUntil { area.table.issues == [first, second] }
        area.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        await feed.publish([second, first])
        try await waitUntil { area.table.issues == [second, first] }
        XCTAssertEqual(area.table.selectedRow, 0)
        try await waitUntil {
            area.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Showing previous results" }
        }
        XCTAssertEqual(area.table.issues, [second, first])
        area.toggle()
        await feed.publish([first])
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(area.table.issues, [second, first])
        area.toggle()
        try await waitUntil { area.table.issues == [first] }
        XCTAssertEqual(area.table.selectedRow, -1)
        area.field.stringValue = ""
        area.applyQuery()
        XCTAssertTrue(area.table.issues.isEmpty)
    }

    func testAppKitSmartAreaIgnoresLateResultsAfterChangingQuery() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let started = expectation(description: "First query started")
        let finished = expectation(description: "Cancelled query returned")
        let fresh = IssuePreview(readableID: "NEW-2", title: "Current issue", status: "Open")
        let lookup = TodoIssueLookup(search: { text in
            if text == "project: OLD" {
                started.fulfill()
                try? await Task.sleep(for: .seconds(5))
                finished.fulfill()
                return [IssuePreview(readableID: "OLD-1", title: "Old issue", status: "Closed")]
            }
            return [fresh]
        }, fetch: { _ in nil })
        let area = TodoSmartArea(defaults: defaults)
        defer { area.stop() }
        area.open(settingsKey: UUID().uuidString, accountID: nil, accounts: testAccounts(lookup))
        area.toggle()
        area.field.stringValue = "project: OLD"
        area.applyQuery()
        await fulfillment(of: [started], timeout: 1)
        area.field.stringValue = "project: NEW"
        area.applyQuery()
        await fulfillment(of: [finished], timeout: 1)
        try await waitUntil { area.table.issues == [fresh] }
    }

    private actor SmartAreaFeed {
        private var pending: [IssuePreview]?
        func publish(_ issues: [IssuePreview]) { pending = issues }
        func next() throws -> [IssuePreview] {
            defer { pending = nil }
            guard let pending else { throw URLError(.notConnectedToInternet) }
            return pending
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    func testAppKitCheckboxesAlignWithTaskTextRegardlessOfMarkerSpacing() throws {
        let view = TodoTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.configure()
        let markdown = "- [ ]test\n- [ ] test\n- [x]  test\n  - [ ] test\n1. [ ] test\n- [ ] "
        view.display(markdown)
        view.layoutSubtreeIfNeeded()
        let manager = try XCTUnwrap(view.layoutManager)
        let buttons = view.subviews.compactMap { $0 as? NSButton }.sorted { $0.frame.minY < $1.frame.minY }
        let text = markdown as NSString
        let markers = RegexTodoChecklistMarkerParser().checklistMarkers(in: markdown)
        XCTAssertEqual(buttons.count, markers.count)
        for (marker, button) in zip(markers.dropLast(), buttons) {
            let start = text.range(of: "test", options: [], range: marker.lineRange).location
            let glyph = manager.glyphIndexForCharacter(at: start)
            let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let position = manager.location(forGlyphAt: glyph)
            let textX = view.textContainerOrigin.x + line.minX + position.x
            let baseline = view.textContainerOrigin.y + line.minY + position.y
            let font = try XCTUnwrap(view.textStorage?.attribute(.font, at: start, effectiveRange: nil) as? NSFont)
            XCTAssertEqual(textX - button.frame.minX, 28, accuracy: 0.5)
            XCTAssertEqual(button.frame.midY, baseline - font.capHeight / 2, accuracy: 0.5)
        }
        XCTAssertEqual(view.string, markdown)
        let last = try XCTUnwrap(buttons.last)
        let emptyFrame = last.frame
        view.insertText("test", replacementRange: view.selectedRange())
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(last.frame, emptyFrame)
        XCTAssertEqual(view.string, markdown + "test")
    }

    func testAppKitPreviewsPreserveTypingCopyAndUndo() async throws {
        let view = TodoTextView(frame: NSRect(x: 0, y: 0, width: 720, height: 360))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.configure()
        let lookup = TodoIssueLookup { id in
            IssuePreview(readableID: id, title: "Fix sync race", status: "In Progress")
        }
        view.setAccounts(testAccounts(lookup))
        let original = "# Today\n\n- [ ] Review 🧭 "
        view.display(original)
        window.makeFirstResponder(view)
        var edits = 0
        view.onEdit = { edits += 1 }
        view.insertText("YT-42", replacementRange: view.selectedRange())
        let selection = view.selectedRange()
        let previews = try await waitForPreviews(1, in: view)
        let preview = try XCTUnwrap(previews.first)
        XCTAssertEqual(preview.accessibilityLabel(), "YT-42, Fix sync race, In Progress")
        XCTAssertGreaterThan(preview.frame.width, 100)
        let checkbox = try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertEqual(preview.frame.midY, checkbox.frame.midY, accuracy: 5)
        XCTAssertEqual(view.selectedRange(), selection)
        XCTAssertEqual(view.string, original + "YT-42")
        XCTAssertEqual(edits, 1)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        view.selectAll(nil)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: view.string.utf16.count))
        XCTAssertTrue(view.writeSelection(to: pasteboard, types: view.writablePasteboardTypes))
        XCTAssertEqual(pasteboard.string(forType: .string), original + "YT-42")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, original)
        XCTAssertFalse(view.subviews.contains { $0 is TodoIssuePreview })
    }

    func testAppKitPastedIssuesWrapAndLeaveFollowingTasksVisible() async throws {
        let view = TodoTextView(frame: NSRect(x: 0, y: 0, width: 720, height: 380))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.configure()
        let lookup = TodoIssueLookup { id in
            if id == "YT-12" {
                return IssuePreview(readableID: id, title: "Fix sync race", status: "In Progress")
            }
            return IssuePreview(readableID: id, title: "Handle invalid dates when updating the project timeline",
                                status: "Done")
        }
        view.setAccounts(testAccounts(lookup))
        view.display("# Today\n\n- [ ] ")
        window.makeFirstResponder(view)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let text = "YT-12\n- [x] Review changes to YT-14 with Sam\n- [ ] Compare YT-12 and YT-14\n- [ ] Ship"
        pasteboard.setString(text, forType: .string)
        XCTAssertTrue(view.readSelection(from: pasteboard, type: .string))
        let previews = try await waitForPreviews(4, in: view)
        XCTAssertEqual(view.string, "# Today\n\n- [ ] " + text)
        for width in [720, 380] {
            window.setContentSize(NSSize(width: width, height: 380))
            view.layoutSubtreeIfNeeded()
            let buttons = view.subviews.compactMap { $0 as? NSButton }.sorted { $0.frame.minY < $1.frame.minY }
            let last = try XCTUnwrap(buttons.last)
            for preview in previews {
                XCTAssertGreaterThan(preview.frame.width, 100)
                XCTAssertLessThan(preview.frame.maxX, view.bounds.width)
                XCTAssertLessThan(preview.frame.maxY, last.frame.minY)
                XCTAssertFalse(previews.contains { $0 !== preview && $0.frame.intersects(preview.frame) })
            }
        }
    }

    func testAppKitUsesCachedIssuesAndDiscardsResponsesAfterSwitchingLists() async throws {
        let view = TodoTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 320))
        view.configure()
        let cached = IssuePreview(readableID: "YT-12", title: "Offline copy", status: "Open")
        let fresh = IssuePreview(readableID: "YT-12", title: "Live copy", status: "Done")
        let (responses, continuation) = AsyncStream.makeStream(of: IssuePreview.self)
        defer { continuation.finish() }
        let lookup = TodoIssueLookup(cached: { _ in [cached] }) { id in
            if id == "YT-12" {
                for await response in responses { return response }
            }
            // Simulate a server returning a different readable ID.
            return fresh
        }
        view.setAccounts(testAccounts(lookup))
        view.display("- [ ] YT-12")
        let initial = try await waitForPreviews(1, in: view)
        XCTAssertEqual(initial.first?.issue, cached)
        view.display("- [ ] YT-123")
        continuation.yield(fresh)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(view.subviews.contains { $0 is TodoIssuePreview })
        XCTAssertEqual(view.string, "- [ ] YT-123")
    }

    func testAppKitLongListSharesOneLookupAndKeepsLastPreviewReachable() async throws {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 240))
        let view = TodoTextView(frame: scroll.bounds)
        view.configure()
        scroll.documentView = view
        let requests = expectation(description: "Fetch YT-12 once")
        requests.assertForOverFulfill = true
        let lookup = TodoIssueLookup { id in
            requests.fulfill()
            return IssuePreview(readableID: id, title: "Handle failed network requests", status: "Blocked")
        }
        view.setAccounts(testAccounts(lookup))
        let text = Array(repeating: "- [ ] Discuss YT-12 with Sam", count: 20).joined(separator: "\n")
        view.display(text)
        let previews = try await waitForPreviews(20, in: view)
        await fulfillment(of: [requests], timeout: 1)
        let bottom = try XCTUnwrap(previews.map { $0.frame.maxY }.max())
        XCTAssertGreaterThan(bottom, 20 * 45)
        XCTAssertLessThanOrEqual(bottom, view.bounds.maxY)
        XCTAssertEqual(view.string, text)
    }

    private func waitForPreviews(_ count: Int, in view: TodoTextView) async throws -> [TodoIssuePreview] {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while view.subviews.compactMap({ $0 as? TodoIssuePreview }).count != count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        view.layoutSubtreeIfNeeded()
        let result = view.subviews.compactMap { $0 as? TodoIssuePreview }
        XCTAssertEqual(result.count, count)
        return result
    }

    func testAppKitTaskEditingAndUndo() throws {
        let view = TodoTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 320))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.configure()
        view.display("# Today\n\n- [ ] Plan release")
        window.makeFirstResponder(view)
        view.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertEqual(button.accessibilityLabel(), "Plan release")
        XCTAssertGreaterThan(button.frame.minY, 20)
        button.performClick(nil)
        XCTAssertEqual(view.string, "# Today\n\n- [x] Plan release")
        XCTAssertEqual(view.progress, "1 of 1 done")
        let undo = try XCTUnwrap(view.undoManager)
        undo.undo()
        XCTAssertEqual(view.string, "# Today\n\n- [ ] Plan release")
        undo.redo()
        XCTAssertEqual(view.string, "# Today\n\n- [x] Plan release")
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        view.insertNewline(nil)
        XCTAssertEqual(view.string, "# Today\n\n- [x] Plan release\n- [ ] ")
        view.insertNewline(nil)
        XCTAssertEqual(view.string, "# Today\n\n- [x] Plan release\n")
    }

    func testAppKitOpensLocalListAndFlushesWhenSwitchingAndClosing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TodoListMarkdownStore(accountID: nil, baseDirectory: folder)
        let lookup = TodoIssueLookup { id in
            IssuePreview(readableID: id, title: "Review project status", status: "In Review")
        }
        let library = TodoDocumentController.instance
        library.configure(store: store, accounts: testAccounts(lookup))
        let controller = try await library.openList()
        let window = try XCTUnwrap(controller.window)
        defer { library.documents.forEach { $0.close() } }
        let view = controller.editor
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertNotNil(view.undoManager)
        XCTAssertFalse(view.undoManager === (controller.document as? TodoDocument)?.undoManager)
        XCTAssertFalse(window.isDocumentEdited)
        let documents = try await store.listDocuments()
        let id = try XCTUnwrap(documents.first?.id)
        view.insertText("Review 🧭 YT-42", replacementRange: view.selectedRange())
        let expected = "# To-do\n\n- [ ] Review 🧭 YT-42"
        XCTAssertEqual(view.string, expected)
        let range = (view.string as NSString).range(of: "YT-42")
        let link = view.textStorage?.attribute(.link, at: range.location, effectiveRange: nil) as? URL
        XCTAssertEqual(link?.absoluteString, "https://example.test/yt/issue/YT-42")
        let first = try XCTUnwrap(controller.document as? TodoDocument)
        try await waitUntil { first.hasUnautosavedChanges }
        view.insertNewline(nil)
        view.insertText("Write release notes", replacementRange: view.selectedRange())
        view.toggleTask(nil)
        view.insertNewline(nil)
        view.insertText("Follow up with design", replacementRange: view.selectedRange())
        let original = view.string
        XCTAssertEqual(original, expected + "\n- [x] Write release notes\n- [ ] Follow up with design")
        controller.newWindowForTab(nil)
        try await waitUntil { window.tabbedWindows?.count == 2 }
        let otherWindow = try XCTUnwrap(window.tabbedWindows?.first { $0 !== window })
        let next = try XCTUnwrap(otherWindow.windowController as? TodoWindowController)
        XCTAssertEqual(window.tabbedWindows?.count, 2)
        XCTAssertTrue(window.tabGroup === otherWindow.tabGroup)
        XCTAssertEqual(next.editor.selectedRange().length, "Untitled".count)
        XCTAssertFalse(otherWindow.isDocumentEdited)
        next.editor.insertText("Next", replacementRange: next.editor.selectedRange())
        next.editor.insertNewline(nil)
        next.editor.insertText("New task", replacementRange: next.editor.selectedRange())
        XCTAssertEqual(next.editor.string, "# Next\n\n- [ ] New task")
        XCTAssertEqual(otherWindow.tab.title, "Next")
        let picker = try XCTUnwrap(otherWindow.toolbar?.items.first?.view as? NSPopUpButton)
        XCTAssertEqual(picker.title, "Next")
        picker.menu?.update()
        XCTAssertEqual(picker.item(at: 0)?.title, "Next")
        XCTAssertEqual(picker.item(withTitle: "To-do")?.state, .off)
        XCTAssertTrue(picker.itemArray.contains { $0.title == "Next" && $0.state == .on })
        let second = try XCTUnwrap(next.document as? TodoDocument)
        try await waitUntil { !first.hasUnautosavedChanges && !second.hasUnautosavedChanges }
        let updated = try await store.listDocuments()
        XCTAssertTrue(updated.contains { $0.name == "Next" })
        let saved = try await store.loadMarkdown(id: id)
        XCTAssertEqual(saved, original)
        let existing = try await library.openList(id: id)
        XCTAssertTrue(existing === controller)
        XCTAssertEqual(library.documents.count, 2)
        _ = try await waitForPreviews(1, in: view)
        XCTAssertEqual(view.string, original)
        view.toggleTask(nil)
        window.performClose(nil)
        try await waitUntil { !window.isVisible && !first.hasUnautosavedChanges }
        let final = try await store.loadMarkdown(id: id)
        XCTAssertEqual(final, original.replacingOccurrences(of: "[ ] Follow", with: "[x] Follow"))
    }

    func testAppKitOpensMarkdownAndUpdatesWindowTabAndPickerTitles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Notes.md")
        let text = "# My tasks\n\n- [ ] Ship 🧭"
        try text.write(to: url, atomically: true, encoding: .utf8)
        let store = TodoListMarkdownStore(accountID: nil, baseDirectory: folder)
        let library = TodoDocumentController.instance
        library.configure(store: store)
        let (opened, _) = try await library.openDocument(withContentsOf: url, display: true)
        defer { opened.close() }
        let document = try XCTUnwrap(opened as? TodoDocument)
        let controller = try XCTUnwrap(document.windowControllers.first as? TodoWindowController)
        let window = try XCTUnwrap(controller.window)
        let picker = try XCTUnwrap(window.toolbar?.items.first?.view as? NSPopUpButton)
        XCTAssertEqual(window.title, "My tasks")
        XCTAssertEqual(picker.title, "My tasks")
        XCTAssertEqual(controller.editor.string, text)
        controller.editor.insertText("Today", replacementRange: NSRange(location: 2, length: 8))
        XCTAssertEqual(window.title, "Today")
        XCTAssertEqual(window.tab.title, "Today")
        XCTAssertEqual(picker.title, "Today")
        let (second, reused) = try await library.openDocument(withContentsOf: url, display: true)
        XCTAssertTrue(reused)
        XCTAssertTrue(second === document)
        try await waitUntil { document.hasUnautosavedChanges }
        try await document.autosave(withImplicitCancellability: false)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# Today\n\n- [ ] Ship 🧭")
        let editor = controller.editor
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        for letter in ["A", "B"] {
            editor.insertText(letter, replacementRange: NSRange(location: NSNotFound, length: 0))
            try await waitUntil { document.hasUnautosavedChanges }
            try await waitUntil { !document.hasUnautosavedChanges }
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), editor.string)
        }
        XCTAssertThrowsError(try document.read(from: Data([0xff]), ofType: TodoDocument.markdownType))
        XCTAssertEqual(controller.editor.string, "# Today\n\n- [ ] Ship 🧭AB")
    }

    func testAppKitPreservesNotesAndConvertsPlainBullets() {
        let view = TodoTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 320))
        view.configure()
        view.display("🧭 Notes\n- Call Sam")
        view.toggleTask(nil)
        XCTAssertEqual(view.string, "🧭 Notes\n- [x] Call Sam")
        view.insertNewline(nil)
        view.deleteBackward(nil)
        XCTAssertEqual(view.string, "🧭 Notes\n- [x] Call Sam\n")
        view.insertText("New note", replacementRange: view.selectedRange())
        view.insertNewline(nil)
        XCTAssertEqual(view.string, "🧭 Notes\n- [x] Call Sam\nNew note\n")
    }

    func testRegexIssueIDParserExtractsNormalizedIDs() {
        let parser = RegexTodoIssueIDParser()
        let markdown = """
        - YT-101 investigate
        - yt-999 should not match lowercase prefix
        - API-7 and API-7 duplicated
        """

        let ids = parser.issueIDs(in: markdown)
        XCTAssertEqual(ids, Set(["YT-101", "API-7"]))
    }

    func testChecklistOnlyTargetsAnUnambiguousIssue() throws {
        let markdown = """
        - [ ] Follow up on YT-12 (https://example.test/issue/YT-12)
        - [ ] Compare YT-12 with API-7
        """
        let parser = RegexTodoChecklistMarkerParser()
        let markers = parser.checklistMarkers(in: markdown)
        XCTAssertEqual(markers.map(\.issueID), ["YT-12", nil])
        let first = try XCTUnwrap(markers.first)
        let completed = parser.applyingCheckState(true, to: markdown, marker: first)
        XCTAssertEqual(completed, markdown.replacingOccurrences(of: "[ ] Follow", with: "[x] Follow"))
        XCTAssertEqual(RegexTodoIssueIDParser().issueIDs(in: completed), ["YT-12", "API-7"])
    }

    func testChecklistParserDetectsChecklistMarkersAndIssueID() {
        let parser = RegexTodoChecklistMarkerParser()
        let markdown = """
        - [ ] First task
          1. [x] YT-42 done task
        2. [X]Immediate
        regular text
        """

        let markers = parser.checklistMarkers(in: markdown)

        XCTAssertEqual(markers.count, 3)
        XCTAssertEqual(markers[0].isChecked, false)
        XCTAssertTrue(markers[0].hasExplicitCheckbox)
        XCTAssertNil(markers[0].issueID)
        XCTAssertEqual(markers[1].isChecked, true)
        XCTAssertTrue(markers[1].hasExplicitCheckbox)
        XCTAssertEqual(markers[1].issueID, "YT-42")
        XCTAssertEqual(markers[2].isChecked, true)
        XCTAssertTrue(markers[2].hasExplicitCheckbox)
    }

    func testChecklistParserAppliesCheckStateToMarkdown() {
        let parser = RegexTodoChecklistMarkerParser()
        let markdown = """
        - [ ] First task
        - [x] YT-7 done task
        """
        let markers = parser.checklistMarkers(in: markdown)
        XCTAssertEqual(markers.count, 2)

        let checked = parser.applyingCheckState(true, to: markdown, marker: markers[0])
        let unchecked = parser.applyingCheckState(false, to: checked, marker: markers[1])

        XCTAssertEqual(
            unchecked,
            """
            - [x] First task
            - [ ] YT-7 done task
            """
        )
    }

    func testChecklistParserDetectsPlainDashAndNumericListMarkers() {
        let parser = RegexTodoChecklistMarkerParser()
        let markdown = """
        - plain bullet
        \t2. numbered bullet
        * unsupported star bullet
        4) unsupported numeric style
        plain text
        """
        let markers = parser.checklistMarkers(in: markdown)
        XCTAssertEqual(markers.count, 2)
        XCTAssertFalse(markers[0].hasExplicitCheckbox)
        XCTAssertFalse(markers[1].hasExplicitCheckbox)
        XCTAssertFalse(markers[0].isChecked)
        XCTAssertFalse(markers[1].isChecked)
    }

    func testChecklistParserToggleOnlyReplacesStateCharacterLength() {
        let parser = RegexTodoChecklistMarkerParser()
        let markdown = "- [ ] plain bullet"
        let markers = parser.checklistMarkers(in: markdown)
        XCTAssertEqual(markers.count, 1)
        let toggled = parser.applyingCheckState(true, to: markdown, marker: markers[0])
        XCTAssertEqual(toggled.count, markdown.count)
        XCTAssertEqual(toggled, "- [x] plain bullet")
    }

    func testChecklistParserTogglePlainListDoesNotModifyMarkdown() {
        let parser = RegexTodoChecklistMarkerParser()
        let markdown = "- plain bullet"
        let markers = parser.checklistMarkers(in: markdown)
        XCTAssertEqual(markers.count, 1)
        XCTAssertFalse(markers[0].hasExplicitCheckbox)

        let toggled = parser.applyingCheckState(true, to: markdown, marker: markers[0])

        XCTAssertEqual(toggled, markdown)
    }

    func testChecklistParserSkipsLinesInsideCodeFence() {
        let parser = RegexTodoChecklistMarkerParser()
        let markdown = """
        - [ ] outside
        ```
        - [x] inside code fence
        ```
        - [x] outside 2
        """
        let markers = parser.checklistMarkers(in: markdown)
        XCTAssertEqual(markers.count, 2)
        XCTAssertEqual(markers[0].isChecked, false)
        XCTAssertEqual(markers[1].isChecked, true)
    }

    func testChecklistDetectorDetectsDashAndNumericListsWithOptionalTabs() {
        let detector = RegexTodoChecklistDetector()
        let markdown = """
        - plain
        \t- tabbed
        1. ordered
        \t2. [x] checked
        3. [ ] unchecked
        * unsupported star
        4) unsupported numeric style
        """

        let matches = detector.checklistLines(in: markdown)

        XCTAssertEqual(matches.map(\.lineIndex), [0, 1, 2, 3, 4])
        XCTAssertEqual(matches.map(\.isChecked), [false, false, false, true, false])
        XCTAssertTrue(matches.allSatisfy { $0.issueID == nil })
    }

    func testDashListContinuationDetectorReturnsIndentationForDashLists() {
        let detector = RegexTodoDashListContinuationDetector()

        XCTAssertEqual(detector.continuationIndentation(in: "- item"), "")
        XCTAssertEqual(detector.continuationIndentation(in: "\t- item"), "\t")
        XCTAssertEqual(detector.continuationIndentation(in: "  - [x] done"), "  ")
        XCTAssertNil(detector.continuationIndentation(in: "1. ordered item"))
        XCTAssertNil(detector.continuationIndentation(in: "* bullet"))
        XCTAssertNil(detector.continuationIndentation(in: "plain text"))
    }

    func testInlineMarkdownParserDetectsInlineElements() {
        let parser = RegexTodoInlineMarkdownParser()
        let markdown = """
        Prefix **bold** *italic* _italic2_ `code` ~~strike~~ [docs](https://example.com/docs)
        """
        let nsText = markdown as NSString
        let matches = parser.matches(in: markdown)

        let boldMatch = matches.first { match in
            if case .bold = match.kind { return true }
            return false
        }
        let italicMatch = matches.first { match in
            if case .italic = match.kind { return true }
            return false
        }
        let codeMatch = matches.first { match in
            if case .code = match.kind { return true }
            return false
        }
        let strikeMatch = matches.first { match in
            if case .strikethrough = match.kind { return true }
            return false
        }
        let linkMatch = matches.first { match in
            if case .link = match.kind { return true }
            return false
        }

        XCTAssertEqual(matches.count, 6)
        XCTAssertEqual(boldMatch.map { nsText.substring(with: $0.contentRange) }, "bold")
        XCTAssertNotNil(italicMatch)
        XCTAssertEqual(codeMatch.map { nsText.substring(with: $0.contentRange) }, "code")
        XCTAssertEqual(strikeMatch.map { nsText.substring(with: $0.contentRange) }, "strike")
        if let linkMatch {
            XCTAssertEqual(nsText.substring(with: linkMatch.contentRange), "docs")
            if case .link(let url) = linkMatch.kind {
                XCTAssertEqual(url.absoluteString, "https://example.com/docs")
            } else {
                XCTFail("Expected link kind")
            }
        } else {
            XCTFail("Expected link match")
        }
    }

    func testViewModelLoadUsesHeadingWhenDocumentIsEmpty() async {
        let store = MockTodoMarkdownStore()
        let issues = MockTodoIssueLinkHandler()
        let listID = UUID()
        let viewModel = TodoListEditorViewModel(
            listID: listID,
            title: "Daily",
            markdownStore: store,
            issueLinkHandler: issues,
            saveDebounceNanoseconds: 0
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.markdown, "# Daily\n\n")
        XCTAssertEqual(store.loadedIDs, [listID])
    }

    func testViewModelSavesAndLoadsIssueStylesAfterMarkdownChange() async {
        let store = MockTodoMarkdownStore()
        let issues = MockTodoIssueLinkHandler()
        let listID = UUID()
        store.loadedMarkdown = "# Sprint\n\n"
        issues.styles = [
            "YT-323": TodoIssueInlineStyle(issueID: "YT-323", status: .done)
        ]
        let viewModel = TodoListEditorViewModel(
            listID: listID,
            title: "Sprint",
            markdownStore: store,
            issueLinkHandler: issues,
            saveDebounceNanoseconds: 0
        )
        await viewModel.load()

        let updated = "# Sprint\n\nYT-323 done"
        viewModel.markdown = updated
        viewModel.handleMarkdownChange(updated)

        // The style refresh debounces 250ms internally; poll for the result
        // instead of racing it with a single fixed sleep.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline, viewModel.issueStyles["YT-323"]?.status != .done {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertEqual(store.savedEntries.last?.markdown, updated)
        XCTAssertEqual(issues.requestedIDs.last, Set(["YT-323"]))
        XCTAssertEqual(viewModel.issueStyles["YT-323"]?.status, .done)
    }

    func testViewModelOpenIssueDelegatesToHandler() async {
        let store = MockTodoMarkdownStore()
        let issues = MockTodoIssueLinkHandler()
        let viewModel = TodoListEditorViewModel(
            listID: UUID(),
            title: "Daily",
            markdownStore: store,
            issueLinkHandler: issues,
            saveDebounceNanoseconds: 0
        )

        await viewModel.openIssue("YT-404")
        XCTAssertEqual(issues.openedIssueIDs, ["YT-404"])
    }

    func testViewModelSetIssueClosedDelegatesToHandler() async {
        let store = MockTodoMarkdownStore()
        let issues = MockTodoIssueLinkHandler()
        let viewModel = TodoListEditorViewModel(
            listID: UUID(),
            title: "Daily",
            markdownStore: store,
            issueLinkHandler: issues,
            saveDebounceNanoseconds: 0
        )

        await viewModel.setIssueClosed(fromChecklist: "YT-404", isClosed: true)
        XCTAssertEqual(issues.closedUpdates.count, 1)
        XCTAssertEqual(issues.closedUpdates.first?.id, "YT-404")
        XCTAssertEqual(issues.closedUpdates.first?.isClosed, true)
    }

    func testViewModelRenameDelegatesAndUpdatesHeading() async {
        let store = MockTodoMarkdownStore()
        let issues = MockTodoIssueLinkHandler()
        let manager = MockTodoListManager()
        let listID = UUID()
        let viewModel = TodoListEditorViewModel(
            listID: listID,
            title: "Old Name",
            markdownStore: store,
            issueLinkHandler: issues,
            todoListManager: manager,
            saveDebounceNanoseconds: 0
        )
        viewModel.markdown = "# Old Name\n\n- item"

        await viewModel.rename(to: "New Name")

        XCTAssertEqual(manager.renameEntries.count, 1)
        XCTAssertEqual(manager.renameEntries.first?.id, listID)
        XCTAssertEqual(manager.renameEntries.first?.name, "New Name")
        XCTAssertEqual(viewModel.title, "New Name")
        XCTAssertTrue(viewModel.markdown.hasPrefix("# New Name"))
    }
}

@MainActor
private final class MockTodoMarkdownStore: TodoListMarkdownStoring {
    var loadedMarkdown: String = ""
    var loadedIDs: [UUID] = []
    var savedEntries: [(id: UUID, markdown: String)] = []
    var savedAttachments: [(id: UUID, data: Data, ext: String)] = []
    var attachmentDataByReference: [String: Data] = [:]

    func loadTodoListMarkdown(id: UUID) async -> String {
        loadedIDs.append(id)
        return loadedMarkdown
    }

    func saveTodoListMarkdown(id: UUID, markdown: String) async {
        savedEntries.append((id: id, markdown: markdown))
    }

    func saveTodoListImageAttachment(id: UUID, data: Data, preferredFileExtension: String) async -> String? {
        savedAttachments.append((id: id, data: data, ext: preferredFileExtension))
        let reference = "\(UUID().uuidString).\(preferredFileExtension)"
        attachmentDataByReference[reference] = data
        return reference
    }

    func loadTodoListImageAttachment(id: UUID, reference: String) async -> Data? {
        attachmentDataByReference[reference]
    }
}

@MainActor
private final class MockTodoIssueLinkHandler: TodoIssueLinkHandling {
    var styles: [String: TodoIssueInlineStyle] = [:]
    var requestedIDs: [Set<String>] = []
    var openedIssueIDs: [String] = []
    var closedUpdates: [(id: String, isClosed: Bool)] = []

    func loadTodoIssueStyles(readableIDs: Set<String>) async -> [String: TodoIssueInlineStyle] {
        requestedIDs.append(readableIDs)
        return styles
    }

    func openIssueFromTodoLink(_ readableID: String) async {
        openedIssueIDs.append(readableID)
    }

    func setIssueClosedFromTodoLink(_ readableID: String, isClosed: Bool) async {
        closedUpdates.append((id: readableID, isClosed: isClosed))
    }
}

@MainActor
private final class MockTodoListManager: TodoListManaging {
    var renameEntries: [(id: UUID, name: String)] = []

    func renameTodoList(id: UUID, name: String) async {
        renameEntries.append((id: id, name: name))
    }
}
