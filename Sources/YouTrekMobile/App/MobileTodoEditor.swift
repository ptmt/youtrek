import SwiftUI

struct MobileTodoEditor: UIViewRepresentable {
    let editor: MobileTodoTextView
    let accounts: TodoAccounts
    let version: UUID

    func makeUIView(context: Context) -> MobileTodoTextView { editor }

    func updateUIView(_ view: MobileTodoTextView, context: Context) {
        view.configureAccounts(accounts, version: version)
    }
}

struct MobileIssueSelection: Identifiable {
    let id = UUID()
    let range: NSRange
    let title: String
    let original: String
    let revision: UUID
}

/// Render controls over the plain Markdown so selection, undo, copy and export all use the same text.
final class MobileTodoTextView: UITextView, UITextViewDelegate {
    static let issueIDsType = "com.potomushto.youtrek.issue-ids"
    var onEdit: ((String) -> Void)?
    var onSummary: ((String, Bool) -> Void)?
    var onCreate: ((MobileIssueSelection) -> Void)?
    private var revision = UUID()
    private var accountVersion: UUID?
    private var accounts = TodoAccounts()
    private let checklist = RegexTodoChecklistMarkerParser()
    private var markers: [TodoChecklistMarkerMatch] = []
    private var matches: [TodoIssueMatch] = []
    private var boxes: [UIButton] = []
    private let placeholder = UILabel()
    private var previews: [(button: UIButton, index: Int, row: Int)] = []
    private var summaries: [TodoIssueReference: IssuePreview] = [:]
    private var lookups: [Task<Void, Never>] = []
    private var refreshed: Set<TodoIssueReference> = []
    private var references: Set<TodoIssueReference> = []
    private var progress = ""
    private var rendering = false
    private var replacing = false
    private let localUndo = UndoManager()
    override var undoManager: UndoManager? { localUndo }

    private var editing: TodoTextEditing {
        TodoTextEditing(text: textStorage.string as NSString, markers: markers, selection: selectedRange)
    }

    private var issueSelection: MobileIssueSelection? {
        guard !accounts.all.isEmpty, markedTextRange == nil, let selection = editing.issueSelection,
              !matches.contains(where: { NSIntersectionRange(selection.range, $0.range).length > 0 }) else { return nil }
        return MobileIssueSelection(range: selection.range, title: selection.title, original: textStorage.string, revision: revision)
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        // Opt into TextKit 1 before loading any content for glyph-based layout.
        _ = layoutManager
        delegate = self
        accessibilityLabel = "Todo list"
        backgroundColor = .systemBackground
        textContainerInset = UIEdgeInsets(top: 20, left: 15, bottom: 36, right: 15)
        keyboardDismissMode = .interactive
        smartQuotesType = .no
        smartDashesType = .no
        autocorrectionType = .no
        isFindInteractionEnabled = true
        placeholder.text = "Type a task…"
        placeholder.textColor = .placeholderText
        placeholder.isAccessibilityElement = false
        addSubview(placeholder)
        let tap = UITapGestureRecognizer(target: self, action: #selector(openIssue(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
        let toolbar = UIToolbar()
        func item(_ label: String, _ symbol: String, _ action: Selector) -> UIBarButtonItem {
            let item = UIBarButtonItem(image: UIImage(systemName: symbol), style: .plain, target: self, action: action)
            item.accessibilityLabel = label
            return item
        }
        toolbar.items = [
            item("Toggle Task", "checklist", #selector(toggleTask)), .flexibleSpace(),
            item("Undo", "arrow.uturn.backward", #selector(undoEdit)), .flexibleSpace(),
            item("Redo", "arrow.uturn.forward", #selector(redoEdit)), .flexibleSpace(),
            item("Hide Keyboard", "keyboard.chevron.compact.down", #selector(hideKeyboard))
        ]
        toolbar.sizeToFit()
        inputAccessoryView = toolbar
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: MobileTodoTextView, _) in
            view.render()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ markdown: String, revision: UUID, selectTitle: Bool) {
        self.revision = revision
        resetLookups()
        text = markdown
        localUndo.removeAllActions()
        selectedRange = selectTitle ? NSRange(location: 2, length: "Untitled".utf16.count)
                                    : NSRange(location: textStorage.length, length: 0)
        render()
        if selectTitle && isEditable { becomeFirstResponder() }
        scrollRangeToVisible(selectedRange)
    }

    func configureAccounts(_ accounts: TodoAccounts, version: UUID) {
        guard version != accountVersion || self.accounts.defaultID != accounts.defaultID else { return }
        accountVersion = version
        self.accounts = accounts
        resetLookups()
        render()
    }

    private func resetLookups() {
        lookups.forEach { $0.cancel() }
        lookups.removeAll()
        refreshed.removeAll()
        summaries.removeAll()
        references.removeAll()
    }

    deinit { lookups.forEach { $0.cancel() } }

    private func render() {
        guard !rendering, markedTextRange == nil else { return }
        rendering = true
        defer { rendering = false }
        let markdown = textStorage.string
        let source = markdown as NSString
        markers = checklist.checklistMarkers(in: markdown)
        matches = accounts.matches(in: markdown)
        updateLookups()
        let font = UIFont.preferredFont(forTextStyle: .body)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = max(font.lineHeight, 24)
        paragraph.paragraphSpacing = 11
        let body: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph
        ]
        let storage = textStorage
        storage.beginEditing()
        storage.setAttributes(body, range: NSRange(location: 0, length: storage.length))
        var offset = 0
        while offset < source.length {
            let line = source.lineRange(for: NSRange(location: offset, length: 0))
            let value = source.substring(with: line)
            if value.hasPrefix("# ") || value.hasPrefix("## ") {
                let level = value.hasPrefix("# ") ? 1 : 2
                let style: UIFont.TextStyle = level == 1 ? .title1 : .title3
                let heading = UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: level == 1 ? 27 : 20, weight: .semibold))
                storage.addAttribute(.font, value: heading, range: line)
                storage.addAttribute(.foregroundColor, value: UIColor.tertiaryLabel, range: NSRange(location: offset, length: level))
            } else if value == "\n", offset > 0, source.hasPrefix("# "), source.lineRange(for: .init(location: 0, length: 0)).length == offset {
                storage.setAttributes([.font: UIFont.systemFont(ofSize: 5)], range: line)
            }
            offset = NSMaxRange(line)
        }
        var tasks = 0, completed = 0, count = 0
        let mono = UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
        let advance = (" " as NSString).size(withAttributes: [.font: mono]).width
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 21)
        for (index, marker) in markers.enumerated() {
            let label = marker.taskText(in: source)
            if !label.isEmpty {
                tasks += 1
                if marker.isChecked { completed += 1 }
            }
            if marker.isChecked {
                storage.addAttributes([.foregroundColor: UIColor.secondaryLabel,
                                       .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: marker.contentRange)
            }
            guard marker.hasExplicitCheckbox else { continue }
            var range = marker.checkboxRange(in: source)
            while NSMaxRange(range) < source.length, source.character(at: NSMaxRange(range)) == 32 { range.length += 1 }
            storage.addAttributes([.foregroundColor: UIColor.clear, .font: mono,
                                   .kern: 34 / CGFloat(range.length) - advance], range: range)
            if count == boxes.count {
                let button = UIButton(type: .system)
                button.addTarget(self, action: #selector(toggleBox(_:)), for: .touchUpInside)
                addSubview(button)
                boxes.append(button)
            }
            let box = boxes[count]
            box.tag = index
            box.accessibilityLabel = label.isEmpty ? "New task" : label
            box.accessibilityValue = marker.isChecked ? "Completed" : "Incomplete"
            box.accessibilityHint = "Toggle completion"
            let symbol = marker.isChecked ? "checkmark.square.fill" : "square"
            box.setImage(UIImage(systemName: symbol, withConfiguration: symbolConfig), for: .normal)
            box.tintColor = marker.isChecked ? .systemBlue : .secondaryLabel
            count += 1
        }
        while boxes.count > count { boxes.removeLast().removeFromSuperview() }
        progress = tasks == 0 ? "" : "\(completed) of \(tasks) done"
        placeholder.font = font
        placeholder.sizeToFit()
        placeholder.isHidden = tasks > 0 || count != 1 || markers.count != 1 || !markdown.hasSuffix("- [ ] ")
        for match in matches {
            storage.addAttributes([.foregroundColor: UIColor.link, .underlineStyle: NSUnderlineStyle.single.rawValue], range: match.range)
        }
        renderPreviews(in: source, paragraph: paragraph)
        storage.endEditing()
        typingAttributes = body
        setNeedsLayout()
        updateSummary()
    }

    private func updateSummary() {
        let available = issueSelection != nil
        let value = progress
        // TextKit also renders during SwiftUI view updates.
        DispatchQueue.main.async { [weak self] in self?.onSummary?(value, available) }
    }

    private func updateLookups() {
        let current = Set(matches.map(\.reference))
        guard current != references else { return }
        lookups.forEach { $0.cancel() }
        lookups.removeAll()
        refreshed.formIntersection(current)
        summaries = summaries.filter { current.contains($0.key) }
        let added = current.subtracting(refreshed)
        references = current
        for (id, group) in Dictionary(grouping: added, by: \.accountID) {
            guard let lookup = accounts.account(id)?.lookup else { continue }
            let ids = Set(group.map(\.id))
            let task = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                let cached = await lookup.cached(Array(ids))
                guard !Task.isCancelled else { return }
                for issue in cached where ids.contains(issue.readableID) {
                    self?.summaries[.init(accountID: id, id: issue.readableID)] = issue
                }
                if !cached.isEmpty { self?.render() }
                await lookup.refresh(ids) { [weak self] issueID, issue in
                    guard !Task.isCancelled else { return }
                    self?.refreshed.insert(.init(accountID: id, id: issueID))
                    if let issue { self?.show(issue, account: id) }
                }
            }
            lookups.append(task)
        }
    }

    private func show(_ issue: IssuePreview, account: UUID) {
        let key = TodoIssueReference(accountID: account, id: issue.readableID)
        guard references.contains(key), summaries[key] != issue else { return }
        summaries[key] = issue
        render()
    }

    private func renderPreviews(in source: NSString, paragraph: NSParagraphStyle) {
        previews.forEach { $0.button.removeFromSuperview() }
        previews.removeAll()
        let groups = Dictionary(grouping: matches) { source.lineRange(for: $0.range) }
        for (line, links) in groups {
            var row = 0
            let index = NSMaxRange(line) - 1
            for match in links {
                guard let issue = summaries[match.reference], let account = accounts.account(match.reference.accountID) else { continue }
                let button = UIButton(type: .system)
                let alias = accounts.all.count > 1 ? account.alias + ":" : ""
                let prefix = links.count > 1 ? alias + issue.readableID + "  " : (match.hasAlias ? "" : alias)
                button.setTitle("\(issue.status)  ·  \(prefix)\(issue.title)", for: .normal)
                button.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
                button.titleLabel?.lineBreakMode = .byTruncatingTail
                button.contentHorizontalAlignment = .leading
                button.tintColor = IssueStatus.from(apiName: issue.status).isClosed ? .systemGreen : .secondaryLabel
                button.accessibilityLabel = "\(account.alias) \(issue.readableID), \(issue.status), \(issue.title)"
                button.addAction(UIAction { _ in UIApplication.shared.open(match.url) }, for: .touchUpInside)
                addSubview(button)
                previews.append((button, index, row))
                row += 1
            }
            if row > 0, let style = paragraph.mutableCopy() as? NSMutableParagraphStyle {
                style.paragraphSpacing += CGFloat(row) * previewHeight
                textStorage.addAttribute(.paragraphStyle, value: style, range: line)
            }
        }
        let trailing = previews.filter { $0.index == source.length - 1 && !source.hasSuffix("\n") }.count
        let bottom = 36 + CGFloat(trailing) * previewHeight
        if textContainerInset.bottom != bottom { textContainerInset.bottom = bottom }
    }

    private var previewHeight: CGFloat { max(29, UIFont.preferredFont(forTextStyle: .footnote).lineHeight + 6) }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !rendering else { return }
        let source = textStorage.string as NSString
        let manager = layoutManager
        let capHeight = UIFont.preferredFont(forTextStyle: .body).capHeight
        for button in boxes {
            guard markers.indices.contains(button.tag) else { continue }
            let marker = markers[button.tag]
            button.isHidden = markedTextRange != nil || NSMaxRange(marker.markerRange) > source.length
            guard !button.isHidden else { continue }
            let index = marker.checkboxRange(in: source).location
            let glyph = manager.glyphIndexForCharacter(at: index)
            let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let location = manager.location(forGlyphAt: glyph)
            let y = textContainerInset.top + line.minY + location.y - capHeight / 2
            let x = textContainerInset.left + line.minX + location.x
            button.frame = CGRect(x: x - 8, y: y - 17, width: 38, height: 34).integral
            placeholder.frame.origin = CGPoint(x: x + 34, y: y - placeholder.bounds.height / 2)
        }
        for preview in previews {
            preview.button.isHidden = markedTextRange != nil || preview.index >= source.length
            guard !preview.button.isHidden else { continue }
            let glyph = manager.glyphIndexForCharacter(at: preview.index)
            let line = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let y = textContainerInset.top + line.maxY + CGFloat(preview.row) * previewHeight
            preview.button.frame = CGRect(x: 54, y: y, width: max(0, bounds.width - 74), height: previewHeight).integral
        }
    }

    @objc private func openIssue(_ tap: UITapGestureRecognizer) {
        guard !matches.isEmpty, markedTextRange == nil else { return }
        let point = tap.location(in: self)
        guard !(hitTest(point, with: nil) is UIControl) else { return }
        let location = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let glyph = layoutManager.glyphIndex(for: location, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs else { return }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        guard let match = matches.first(where: { NSLocationInRange(index, $0.range) }),
              layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
                .contains(location) else { return }
        UIApplication.shared.open(match.url)
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        if !rendering && !replacing { updateSummary() }
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !replacing else { return }
        render()
        onEdit?(textStorage.string)
    }

    override func insertText(_ value: String) {
        if value == "\n", markedTextRange == nil, let edit = editing.newline {
            apply(edit)
        } else {
            super.insertText(value)
        }
    }

    override func deleteBackward() {
        if markedTextRange == nil, let edit = editing.deleteMarker {
            apply(edit)
        } else {
            super.deleteBackward()
        }
    }

    private func apply(_ edit: TodoTextEdit, restoring selection: NSRange? = nil) {
        guard isEditable, markedTextRange == nil, NSMaxRange(edit.range) <= textStorage.length else { return }
        let inserted = NSRange(location: edit.range.location, length: edit.replacement.utf16.count)
        if inserted.length == 0, edit.range.length == 0 {
            selectedRange = edit.range
            return
        }
        let undo = TodoTextEdit(range: inserted, replacement: (textStorage.string as NSString).substring(with: edit.range))
        let previous = selectedRange
        localUndo.registerUndo(withTarget: self) { view in view.apply(undo, restoring: previous) }
        replacing = true
        textStorage.replaceCharacters(in: edit.range, with: edit.replacement)
        selectedRange = selection ?? NSRange(location: NSMaxRange(inserted), length: 0)
        replacing = false
        textViewDidChange(self)
        if selection == nil { scrollRangeToVisible(selectedRange) }
    }

    @objc private func toggleBox(_ sender: UIButton) {
        guard markers.indices.contains(sender.tag) else { return }
        apply(markers[sender.tag].toggleEdit, restoring: selectedRange)
    }

    @objc func toggleTask() {
        let line = (textStorage.string as NSString).lineRange(for: .init(location: selectedRange.location, length: 0))
        let edit = markers.first { $0.lineRange.location == line.location }?.toggleEdit
            ?? TodoTextEdit(range: NSRange(location: line.location, length: 0), replacement: "- [ ] ")
        let delta = edit.replacement.utf16.count - edit.range.length
        let start = selectedRange.location + (selectedRange.location >= edit.range.location ? delta : 0)
        let end = NSMaxRange(selectedRange) + (NSMaxRange(selectedRange) >= edit.range.location ? delta : 0)
        apply(edit, restoring: NSRange(location: start, length: end - start))
    }

    @objc func addTask() {
        becomeFirstResponder()
        let prefix = textStorage.length == 0 || textStorage.string.hasSuffix("\n") ? "" : "\n"
        apply(.init(range: NSRange(location: textStorage.length, length: 0), replacement: prefix + "- [ ] "))
    }

    @objc func createIssue() {
        if let issueSelection { onCreate?(issueSelection) }
    }

    func replaceSelection(_ selection: MobileIssueSelection, with issue: IssuePreview, account: TodoAccount) -> Bool {
        guard selection.revision == revision, textStorage.string.utf16.elementsEqual(selection.original.utf16),
              accounts.account(account.id) != nil, isEditable, markedTextRange == nil else { return false }
        let qualified = accounts.all.count > 1 || accounts.defaultID != account.id
        apply(.init(range: selection.range, replacement: (qualified ? account.alias + ":" : "") + issue.readableID))
        show(issue, account: account.id)
        return true
    }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard issueSelection != nil else { return UIMenu(children: suggestedActions) }
        let action = UIAction(title: "Create YouTrack Issue") { [weak self] _ in self?.createIssue() }
        return UIMenu(children: [action] + suggestedActions)
    }

    func appendIssues(_ ids: String) {
        guard !ids.isEmpty else { return }
        let source = textStorage.string
        let end = NSRange(location: textStorage.length, length: 0)
        let prefix: String
        if let last = markers.last, last.hasExplicitCheckbox, !last.isChecked,
           NSMaxRange(last.lineRange) == end.location, !source.hasSuffix("\n"), last.taskText(in: source as NSString).isEmpty {
            prefix = source.hasSuffix("]") ? " " : ""
        } else {
            prefix = (source.isEmpty || source.hasSuffix("\n") ? "" : "\n") + "- [ ] "
        }
        let tasks = ids.components(separatedBy: "\n").joined(separator: "\n- [ ] ")
        apply(.init(range: end, replacement: prefix + tasks))
    }

    override func paste(_ sender: Any?) {
        if let data = UIPasteboard.general.data(forPasteboardType: Self.issueIDsType),
           let ids = String(data: data, encoding: .utf8), !ids.isEmpty {
            apply(editing.pasteIssues(ids))
        } else {
            super.paste(sender)
        }
    }

    @objc private func hideKeyboard() { resignFirstResponder() }
    @objc private func undoEdit() { localUndo.undo() }
    @objc private func redoEdit() { localUndo.redo() }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(toggleTask)),
            UIKeyCommand(input: "\r", modifierFlags: [.command, .shift], action: #selector(addTask)),
            UIKeyCommand(input: "i", modifierFlags: [.command, .shift], action: #selector(createIssue))
        ]
    }
}
