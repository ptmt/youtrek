import UIKit
import XCTest
@testable import YouTrekMobile

@MainActor
final class MobileTodoTests: XCTestCase {
    private func makeEditor(_ markdown: String) -> MobileTodoTextView {
        let view = MobileTodoTextView(frame: CGRect(x: 0, y: 0, width: 350, height: 500), textContainer: nil)
        view.display(markdown, revision: UUID(), selectTitle: false)
        view.layoutIfNeeded()
        return view
    }

    func testTaskControlsAndReturn() async throws {
        let original = "# Today\n\n  - [ ] Plan 🧭"
        let view = makeEditor(original)
        let button = try XCTUnwrap(view.subviews.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "Plan 🧭" })
        let point = CGPoint(x: button.frame.midX, y: button.frame.midY)
        XCTAssertTrue(view.hitTest(point, with: nil) === button)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(view.text, "# Today\n\n  - [x] Plan 🧭")
        XCTAssertEqual(view.selectedRange.location, original.utf16.count)
        view.toggleTask()
        XCTAssertEqual(view.text, original)
        view.insertText("\n")
        XCTAssertEqual(view.text, original + "\n  - [ ] ")
        view.insertText("\n")
        XCTAssertEqual(view.text, original + "\n")
        view.insertText("Note")
        view.toggleTask()
        XCTAssertEqual(view.text, original + "\n- [ ] Note")
        view.addTask()
        XCTAssertEqual(view.text, original + "\n- [ ] Note\n- [ ] ")
        view.deleteBackward()
        XCTAssertEqual(view.text, original + "\n- [ ] Note\n")
    }

    func testTypingUpdatesMarkdownAndProgress() async throws {
        let view = makeEditor("# To-do\n\n- [ ] ")
        var lastEdit: String?
        let typed = expectation(description: "Task counted")
        let done = expectation(description: "Task completed")
        view.onEdit = { lastEdit = $0 }
        view.onSummary = { value, _ in
            if value == "0 of 1 done" { typed.fulfill() }
            if value == "1 of 1 done" { done.fulfill() }
        }
        view.insertText("Book tickets")
        await fulfillment(of: [typed], timeout: 2)
        XCTAssertEqual(lastEdit, "# To-do\n\n- [ ] Book tickets")
        view.toggleTask()
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(lastEdit, "# To-do\n\n- [x] Book tickets")
    }

    func testIssueReplacementAndUndo() async throws {
        let original = "- [ ]   Write report  \n"
        let view = makeEditor(original)
        let issue = IssuePreview(readableID: "YT-12", title: "Report", status: "Open")
        let account = TodoAccount(id: UUID(), alias: "work", label: "Work", baseURL: URL(string: "https://example.test/api")!,
                                  lookup: TodoIssueLookup(fetch: { _ in issue }))
        view.configureAccounts(TodoAccounts(all: [account], defaultID: account.id), version: UUID())
        var request: MobileIssueSelection?
        view.onCreate = { request = $0 }
        view.selectedRange = NSRange(location: 0, length: original.utf16.count)
        view.createIssue()
        let selection = try XCTUnwrap(request)
        XCTAssertEqual(selection.title, "Write report")
        XCTAssertTrue(view.replaceSelection(selection, with: issue, account: account))
        XCTAssertEqual(view.text, "- [ ]   YT-12  \n")
        XCTAssertFalse(view.replaceSelection(selection, with: issue, account: account))
        view.undoManager?.undo()
        XCTAssertEqual(view.text, original)
        view.display(original, revision: UUID(), selectTitle: false)
        XCTAssertFalse(view.replaceSelection(selection, with: issue, account: account))
    }

    func testPreviewAndCodeBlockDoNotChangeMarkdown() async throws {
        let text = "# Work\n\n- [ ] YT-42\n- [ ] Next\n```\n- [x] Ignore\n```"
        let view = makeEditor(text)
        let account = TodoAccount(id: UUID(), alias: "work", label: "Work", baseURL: URL(string: "https://example.test/api")!,
                                  lookup: TodoIssueLookup(fetch: { id in
            IssuePreview(readableID: id, title: "Remote title", status: "Open")
        }))
        view.configureAccounts(TodoAccounts(all: [account], defaultID: account.id), version: UUID())
        try await Task.sleep(for: .milliseconds(500))
        view.layoutIfNeeded()
        XCTAssertEqual(view.text, text)
        let labels = view.subviews.compactMap { ($0 as? UIButton)?.accessibilityLabel }
        XCTAssertTrue(labels.contains("work YT-42, Open, Remote title"))
        XCTAssertFalse(labels.contains("Ignore"))
        let buttons = view.subviews.compactMap { $0 as? UIButton }
        let preview = try XCTUnwrap(buttons.first { $0.accessibilityLabel == "work YT-42, Open, Remote title" })
        let next = try XCTUnwrap(buttons.first { $0.accessibilityLabel == "Next" })
        XCTAssertLessThanOrEqual(preview.frame.maxY, next.frame.minY)
    }

    func testSmartAreaTasksAppendWithoutReplacingSelection() async throws {
        let original = "# Plan\n\n- [ ] Call\n- [ ] "
        let view = makeEditor(original)
        view.selectedRange = NSRange(location: 2, length: 4)
        var saved: String?
        view.onEdit = { saved = $0 }
        view.appendIssues("work:YT-42\nhome:YT-42")
        XCTAssertEqual(saved, original + "work:YT-42\n- [ ] home:YT-42")
        view.undoManager?.undo()
        XCTAssertEqual(saved, original)
        XCTAssertEqual(view.selectedRange, NSRange(location: 2, length: 4))
        view.undoManager?.redo()
        view.appendIssues("work:YT-43")
        XCTAssertEqual(saved, original + "work:YT-42\n- [ ] home:YT-42\n- [ ] work:YT-43")
    }

    func testAccountDefaultSurvivesSwitchAndDoesNotMoveList() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = MobileTodoLibrary(defaults: defaults, baseDirectory: root)
        func account(_ name: String) -> TodoAccount {
            TodoAccount(id: UUID(), alias: name, label: name, baseURL: URL(string: "https://\(name).test/api")!,
                        lookup: TodoIssueLookup(fetch: { _ in nil }))
        }
        let work = account("work"), home = account("home")
        let accounts = TodoAccounts(all: [work, home], defaultID: work.id)
        await library.configure(accounts)
        let url = try XCTUnwrap(library.document?.fileURL)
        library.setDefault(home.id)
        await library.create(accounts: accounts)
        XCTAssertEqual(library.defaultID, work.id)
        await library.open(url, accounts: accounts)
        XCTAssertEqual(library.defaultID, home.id)
        XCTAssertEqual(library.sections.first { $0.id == work.id }?.lists.count, 2)
        XCTAssertEqual(library.sections.first { $0.id == home.id }?.lists.count, 0)
        _ = await library.document?.close()
    }

    func testOfflineLibrarySwitchFlushesAndReopensMarkdownInPlace() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MobileTodoLibrary(baseDirectory: root)
        let accounts = TodoAccounts()
        await library.configure(accounts)
        let first = try XCTUnwrap(library.document)
        XCTAssertEqual(first.markdown, "# To-do\n\n- [ ] ")
        library.edit("# Trip\n\n- [x] Pack")
        XCTAssertEqual(library.title, "Trip")
        await library.create(accounts: accounts)
        XCTAssertEqual(library.title, "Untitled")
        XCTAssertEqual(try String(contentsOf: first.fileURL, encoding: .utf8), "# Trip\n\n- [x] Pack")
        let external = root.appendingPathComponent("Notes.md")
        try "Some notes".write(to: external, atomically: true, encoding: .utf8)
        await library.open(external, accounts: accounts)
        XCTAssertEqual(library.title, "Notes")
        library.edit("# Edited")
        await library.open(first.fileURL, accounts: accounts)
        XCTAssertEqual(library.title, "Trip")
        XCTAssertEqual(try String(contentsOf: external, encoding: .utf8), "# Edited")
        _ = await library.document?.close()
        XCTAssertNil(library.errorMessage)
    }
}
