import AppKit

/// The backing string stays in Markdown, including when a checkbox is displayed.
final class TodoTextView: NSTextView, @MainActor NSLayoutManagerDelegate {
    private var accounts = TodoAccounts()
    private var lookupTasks: [Task<Void, Never>] = []
    // Each preview is anchored to the last UTF-16 character of its reference.
    private var anchors: [TodoIssueReference: [(index: Int, prefix: TodoIssuePreview.Prefix)]] = [:]
    private var refreshedIDs: Set<TodoIssueReference> = []
    private var summaries: [TodoIssueReference: IssuePreview] = [:]
    private var previews: [Int: TodoIssuePreview] = [:]

    var onEdit: (() -> Void)?
    private let checklist = RegexTodoChecklistMarkerParser()
    private var markers: [TodoChecklistMarkerMatch] = []
    private var buttons: [NSButton] = []
    private let checkboxWidth: CGFloat = 28
    private let bodyFont = NSFont.systemFont(ofSize: 16)
    private let placeholder = NSTextField(labelWithString: "Type a task…")

    private(set) var progress = ""

    deinit { lookupTasks.forEach { $0.cancel() } }

    func setEditing(_ enabled: Bool) {
        isEditable = enabled
        buttons.forEach { $0.isEnabled = enabled }
    }

    func configure() {
        layoutManager?.delegate = self
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFindBar = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainer?.widthTracksTextView = true
        textContainerInset = NSSize(width: 34, height: 26)
        font = bodyFont
        placeholder.font = bodyFont
        placeholder.textColor = .placeholderTextColor
        placeholder.sizeToFit()
        placeholder.isHidden = true
        placeholder.setAccessibilityElement(false)
        addSubview(placeholder)
        backgroundColor = .textBackgroundColor
        setAccessibilityLabel("Todo list")
    }

    func setAccounts(_ accounts: TodoAccounts) {
        self.accounts = accounts
        clearPreviews()
        if !hasMarkedText() { render() }
    }

    private func clearPreviews() {
        lookupTasks.forEach { $0.cancel() }
        lookupTasks.removeAll()
        anchors.removeAll()
        refreshedIDs.removeAll()
        summaries.removeAll()
        previews.values.forEach { $0.removeFromSuperview() }
        previews.removeAll()
    }

    func display(_ markdown: String) {
        clearPreviews()
        string = markdown
        render()
        setSelectedRange(NSRange(location: (markdown as NSString).length, length: 0))
        scrollRangeToVisible(selectedRange())
        undoManager?.removeAllActions()
    }

    override func didChangeText() {
        super.didChangeText()
        if !hasMarkedText() { render() }
        onEdit?()
    }

    private func render() {
        guard let storage = textStorage else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 8
        paragraph.minimumLineHeight = 22
        let body: [NSAttributedString.Key: Any] = [
            .font: bodyFont, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph
        ]
        let markdown = string
        markers = checklist.checklistMarkers(in: markdown)
        storage.beginEditing()
        storage.setAttributes(body, range: NSRange(location: 0, length: storage.length))
        let text = markdown as NSString
        var followsTitle = false
        var offset = 0
        while offset < text.length {
            let line = text.lineRange(for: NSRange(location: offset, length: 0))
            let value = text.substring(with: line)
            if followsTitle, value == "\n" {
                storage.setAttributes([.font: NSFont.systemFont(ofSize: 6)], range: line)
            }
            if value.hasPrefix("# ") || value.hasPrefix("## ") {
                let level = value.hasPrefix("# ") ? 1 : 2
                storage.addAttribute(.font, value: NSFont.systemFont(ofSize: level == 1 ? 26 : 19, weight: .semibold), range: line)
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: NSRange(location: offset, length: level))
            }
            followsTitle = offset == 0 && value.hasPrefix("# ")
            offset = NSMaxRange(line)
        }

        let markerFont = NSFont.monospacedSystemFont(ofSize: bodyFont.pointSize, weight: .regular)
        let advance = (" " as NSString).size(withAttributes: [.font: markerFont]).width
        for marker in markers {
            if marker.isChecked {
                let content = contentRange(marker)
                storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor,
                                       .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: content)
            }
            if marker.hasExplicitCheckbox {
                // Fit the hidden marker and its separator into a fixed column without editing the Markdown.
                var range = checkboxRange(marker)
                while NSMaxRange(range) < text.length, text.character(at: NSMaxRange(range)) == 32 {
                    range.length += 1
                }
                let kern = checkboxWidth / CGFloat(range.length) - advance
                storage.addAttributes([.foregroundColor: NSColor.clear, .font: markerFont, .kern: kern], range: range)
            }
        }
        let matches = accounts.matches(in: markdown)
        for match in matches {
            let alias = accounts.account(match.reference.accountID)?.alias ?? "YouTrack"
            storage.addAttributes([.link: match.url, .toolTip: "Open \(match.reference.id) in \(alias)",
                                   .foregroundColor: NSColor.linkColor], range: match.range)
        }
        storage.endEditing()
        typingAttributes = body
        updateButtons()
        updateIssues(matches)
    }

    private func updateIssues(_ matches: [TodoIssueMatch]) {
        guard let storage = textStorage else { return }
        let previousIDs = Set(anchors.keys)
        anchors.removeAll(keepingCapacity: true)
        var active: [Int: TodoIssueReference] = [:]
        let lines = Dictionary(grouping: matches) { storage.mutableString.lineRange(for: $0.range).location }
        for line in lines.values {
            for match in line {
                let index = NSMaxRange(match.range) - 1
                active[index] = match.reference
                let prefix: TodoIssuePreview.Prefix
                if line.count > 1 { prefix = .issueID }
                else if accounts.all.count > 1 && !match.hasAlias { prefix = .account }
                else { prefix = .none }
                anchors[match.reference, default: []].append((index, prefix))
            }
        }

        let ids = Set(anchors.keys)
        for (index, preview) in previews where active[index] != preview.reference {
            previews.removeValue(forKey: index)?.removeFromSuperview()
            if index < storage.length { invalidatePreview(at: index) }
        }
        summaries = summaries.filter { ids.contains($0.key) }
        for (reference, issue) in summaries { positionPreview(issue, for: reference) }

        guard ids != previousIDs else { return }
        lookupTasks.forEach { $0.cancel() }
        lookupTasks.removeAll()
        refreshedIDs.formIntersection(ids)
        let missing = ids.subtracting(refreshedIDs)
        guard !missing.isEmpty else { return }
        for (accountID, references) in Dictionary(grouping: missing, by: \.accountID) {
            guard let lookup = accounts.account(accountID)?.lookup else { continue }
            let ids = Set(references.map(\.id))
            lookupTasks.append(Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                let cached = await lookup.cached(Array(ids))
                guard !Task.isCancelled else { return }
                for issue in cached where ids.contains(issue.readableID) {
                    self?.showPreview(issue, accountID: accountID)
                }
                await lookup.refresh(ids) { [weak self] id, issue in
                    guard !Task.isCancelled else { return }
                    self?.refreshedIDs.insert(.init(accountID: accountID, id: id))
                    if let issue { self?.showPreview(issue, accountID: accountID) }
                }
            })
        }
    }

    private func showPreview(_ issue: IssuePreview, accountID: UUID) {
        let reference = TodoIssueReference(accountID: accountID, id: issue.readableID)
        summaries[reference] = issue
        positionPreview(issue, for: reference)
    }

    private func positionPreview(_ issue: IssuePreview, for reference: TodoIssueReference) {
        guard !hasMarkedText(), let locations = anchors[reference],
              let account = accounts.account(reference.accountID) else { return }
        for (index, prefix) in locations {
            if let previous = previews[index], previous.issue == issue, previous.prefix == prefix { continue }
            previews[index]?.removeFromSuperview()
            let preview = TodoIssuePreview(issue: issue, prefix: prefix, account: account, qualify: accounts.all.count > 1)
            previews[index] = preview
            addSubview(preview)
            invalidatePreview(at: index)
        }
    }

    private func invalidatePreview(at index: Int) {
        layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: index, length: 1),
                                        actualCharacterRange: nil)
        needsLayout = true
    }

    // TextKit supplies the actual width after wrapping, tabs, indentation and font changes.
    // Keep short previews beside the text and reserve extra rows within the same fragment otherwise.
    func layoutManager(_ manager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>,
                       baselineOffset baseline: UnsafeMutablePointer<CGFloat>,
                       in container: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
        guard !previews.isEmpty, range.length > 0 else { return false }
        let characters = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
        let items = (characters.location..<NSMaxRange(characters)).compactMap { previews[$0] }
        guard let first = items.first else { return false }
        let padding = container.lineFragmentPadding
        let start = used.pointee.maxX - rect.pointee.minX + 10
        let available = rect.pointee.width - padding - start
        let height = TodoIssuePreview.rowHeight
        if items.count == 1, first.prefix != .issueID, available >= min(first.preferredWidth, 240) {
            first.relativeFrame = NSRect(x: start, y: baseline.pointee - 17,
                                         width: min(first.preferredWidth, available), height: height)
            return false
        }
        let indent = padding + checkboxWidth - 2
        let width = max(0, rect.pointee.width - indent - padding)
        for (row, item) in items.enumerated() {
            item.relativeFrame = NSRect(x: indent, y: baseline.pointee + 6 + CGFloat(row) * height,
                                        width: min(width, item.preferredWidth), height: height)
        }
        rect.pointee.size.height += CGFloat(items.count) * height
        return true
    }

    private func contentRange(_ marker: TodoChecklistMarkerMatch) -> NSRange {
        let start = NSMaxRange(marker.markerRange)
        return NSRange(location: start, length: NSMaxRange(marker.lineRange) - start)
    }

    private func taskText(_ marker: TodoChecklistMarkerMatch) -> String {
        textStorage?.mutableString.substring(with: contentRange(marker))
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func checkboxRange(_ marker: TodoChecklistMarkerMatch) -> NSRange {
        let start = marker.stateRange.location - 1
        if start >= 2, textStorage?.mutableString.substring(with: NSRange(location: start - 2, length: 2)) == "- " {
            return NSRange(location: start - 2, length: 5)
        }
        return NSRange(location: start, length: 3)
    }

    private func updateButtons() {
        var count = 0
        var tasks = 0
        var completed = 0
        for (index, marker) in markers.enumerated() {
            let label = taskText(marker)
            if !label.isEmpty {
                tasks += 1
                if marker.isChecked { completed += 1 }
            }
            guard marker.hasExplicitCheckbox else { continue }
            if count == buttons.count {
                let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleCheckbox(_:)))
                button.setAccessibilityHelp("Toggle completion")
                addSubview(button)
                buttons.append(button)
            }
            let button = buttons[count]
            button.tag = index
            button.state = marker.isChecked ? .on : .off
            button.setAccessibilityLabel(label.isEmpty ? "New task" : label)
            button.toolTip = "Toggle task (⌘↩)"
            count += 1
        }
        progress = tasks == 0 ? "" : "\(completed) of \(tasks) done"
        while buttons.count > count { buttons.removeLast().removeFromSuperview() }
        placeholder.isHidden = tasks > 0 || count != 1 || markers.count != 1 || !string.hasSuffix("- [ ] ")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let layoutManager, let textContainer, let textStorage else { return }
        for (index, preview) in previews {
            preview.isHidden = index >= textStorage.length || hasMarkedText()
            guard !preview.isHidden else { continue }
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            preview.frame = preview.relativeFrame.offsetBy(dx: textContainerOrigin.x + line.minX,
                                                           dy: textContainerOrigin.y + line.minY).integral
        }
        for button in buttons {
            guard markers.indices.contains(button.tag) else { continue }
            let marker = markers[button.tag]
            guard marker.hasExplicitCheckbox, NSMaxRange(marker.markerRange) <= textStorage.length else { continue }
            let range = checkboxRange(marker)
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let baseline = textContainerOrigin.y + line.minY + layoutManager.location(forGlyphAt: glyphs.location).y
            let centerY = baseline - bodyFont.capHeight / 2
            button.frame = NSRect(x: (textContainerOrigin.x + rect.minX).rounded(),
                                  y: (centerY - 10).rounded(), width: 20, height: 20)
            if !placeholder.isHidden {
                placeholder.setFrameOrigin(NSPoint(x: button.frame.minX + checkboxWidth - 2,
                                                   y: baseline - placeholder.firstBaselineOffsetFromTop))
            }
        }
    }

    @objc private func toggleCheckbox(_ sender: NSButton) {
        guard markers.indices.contains(sender.tag) else { return }
        toggle(markers[sender.tag])
        window?.makeFirstResponder(self)
    }

    private func toggle(_ marker: TodoChecklistMarkerMatch) {
        guard isEditable, !hasMarkedText() else { return }
        breakUndoCoalescing()
        let selection = selectedRange()
        let editRange = marker.hasExplicitCheckbox
            ? marker.stateRange : NSRange(location: NSMaxRange(marker.markerRange), length: 0)
        let replacement = marker.hasExplicitCheckbox ? (marker.isChecked ? " " : "x") : "[x] "
        insertText(replacement, replacementRange: editRange)
        let delta = replacement.utf16.count - editRange.length
        let start = selection.location + (selection.location >= editRange.location ? delta : 0)
        let end = NSMaxRange(selection) + (NSMaxRange(selection) >= editRange.location ? delta : 0)
        setSelectedRange(NSRange(location: start, length: end - start))
        breakUndoCoalescing()
    }

    @objc func toggleTask(_ sender: Any?) {
        guard isEditable, !hasMarkedText() else { return }
        let selection = selectedRange()
        let line = (string as NSString).lineRange(for: NSRange(location: selection.location, length: 0))
        if let marker = markers.first(where: { $0.lineRange.location == line.location }) {
            toggle(marker)
        } else {
            insertText("- [ ] ", replacementRange: NSRange(location: line.location, length: 0))
            setSelectedRange(NSRange(location: selection.location + 6, length: selection.length))
        }
    }

    @objc func addTask(_ sender: Any?) {
        guard isEditable else { return }
        let prefix = string.isEmpty || string.hasSuffix("\n") ? "" : "\n"
        insertText(prefix + "- [ ] ", replacementRange: NSRange(location: string.utf16.count, length: 0))
        window?.makeFirstResponder(self)
        scrollRangeToVisible(selectedRange())
    }

    private(set) weak var issueSheet: TodoIssueSheet?
    var issueDefaults = UserDefaults.standard

    // Keep checkbox syntax, whitespace and line endings outside the replacement.
    private var issueSelection: (range: NSRange, title: String)? {
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1, selectedRange().length > 0 else { return nil }
        let text = string as NSString
        let selection = selectedRange()
        let trimmed = text.substring(with: selection).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .newlines) == nil else { return nil }
        var range = text.range(of: trimmed, options: .literal, range: selection)
        if let marker = markers.first(where: { NSLocationInRange(range.location, $0.markerRange) }) {
            range = NSIntersectionRange(range, contentRange(marker))
            guard range.length > 0 else { return nil }
        }
        let title = text.substring(with: range).trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        range = text.range(of: title, options: .literal, range: range)
        guard range.location != NSNotFound else { return nil }
        var containsLink = false
        textStorage?.enumerateAttribute(.link, in: range) { link, _, stop in
            if link != nil { containsLink = true; stop.pointee = true }
        }
        guard !containsLink else { return nil }
        return (range, title)
    }

    var canCreateIssue: Bool { !accounts.all.isEmpty && issueSelection != nil }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        if issueSelection != nil, menu.indexOfItem(withTarget: self, andAction: #selector(createIssue(_:))) < 0 {
            menu.insertItem(.separator(), at: 0)
            let item = menu.insertItem(withTitle: "Create YouTrack Issue…", action: #selector(createIssue(_:)),
                                       keyEquivalent: "", at: 0)
            item.target = self
        }
        return menu
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(createIssue(_:)) {
            return issueSelection != nil && window?.attachedSheet == nil
        }
        return super.validateMenuItem(menuItem)
    }

    @objc func createIssue(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, let selection = issueSelection else { return }
        guard !accounts.all.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "Connect a YouTrack account first"
            alert.informativeText = "Choose YouTrack → Add Account… to connect a server."
            alert.beginSheetModal(for: window)
            return
        }
        let original = string
        let sheet = TodoIssueSheet(accounts: accounts, title: selection.title, defaults: issueDefaults) { [weak self] account, issue in
            guard let self else { return }
            let qualified = "\(account.alias):\(issue.readableID)"
            let reference = accounts.all.count == 1 && accounts.defaultID == account.id ? issue.readableID : qualified
            guard isEditable, string.utf16.elementsEqual(original.utf16), accounts.account(account.id) != nil else {
                let alert = NSAlert()
                alert.messageText = "Created \(qualified)"
                alert.informativeText = "The list changed, so the selection was left untouched."
                alert.addButton(withTitle: "Copy ID")
                alert.addButton(withTitle: "OK")
                alert.beginSheetModal(for: window) { response in
                    if response == .alertFirstButtonReturn {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(qualified, forType: .string)
                    }
                }
                return
            }
            window.makeFirstResponder(self)
            breakUndoCoalescing()
            insertText(reference, replacementRange: selection.range)
            breakUndoCoalescing()
            showPreview(issue, accountID: account.id)
        }
        issueSheet = sheet
        sheet.present(on: window)
    }

    // Keep copied IDs plain in other apps. Here, continue an existing task or start a checklist.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.todoIssueIDs] + super.readablePasteboardTypes
    }

    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard isEditable, type == .todoIssueIDs,
              let value = pasteboard.string(forType: type), !value.isEmpty else {
            return super.readSelection(from: pasteboard, type: type)
        }
        let selection = selectedRange()
        let text = string as NSString
        let line = text.lineRange(for: selection)
        let before = text.substring(with: NSRange(location: line.location, length: selection.location - line.location))
        let after = text.substring(with: NSRange(location: NSMaxRange(selection), length: NSMaxRange(line) - NSMaxRange(selection)))
        let indent = before.prefix { $0 == " " || $0 == "\t" }
        let emptyLine = before == indent && after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let prefix = emptyLine ? "- [ ] " : ""
        let tasks = value.components(separatedBy: "\n").joined(separator: "\n\(indent)- [ ] ")
        insertText(prefix + tasks, replacementRange: selection)
        return true
    }

    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, !hasMarkedText(),
           let marker = markers.first(where: { marker in
               guard marker.hasExplicitCheckbox else { return false }
               let end = NSMaxRange(marker.markerRange)
               return selection.location == end || (selection.location == end + 1
                   && (string as NSString).character(at: end) == 32)
           }) {
            let start = checkboxRange(marker).location
            insertText("", replacementRange: NSRange(location: start, length: selection.location - start))
            return
        }
        super.deleteBackward(sender)
    }

    override func insertNewline(_ sender: Any?) {
        let selection = selectedRange()
        let line = (string as NSString).lineRange(for: selection)
        if selection.length == 0, line.location == 0, string.hasPrefix("# "),
           (string as NSString).substring(from: selection.location) == "\n\n- [ ] " {
            setSelectedRange(NSRange(location: string.utf16.count, length: 0))
            return
        }
        guard selection.length == 0, !hasMarkedText(),
              let marker = markers.first(where: { $0.lineRange.location == line.location }),
              selection.location >= NSMaxRange(marker.markerRange) else {
            super.insertNewline(sender)
            return
        }
        let prefix = (string as NSString).substring(with: marker.markerRange)
        guard prefix.trimmingCharacters(in: .whitespaces).hasPrefix("-") else {
            super.insertNewline(sender)
            return
        }
        if taskText(marker).isEmpty {
            let length = (string as NSString).substring(with: line).trimmingCharacters(in: .newlines).utf16.count
            insertText("", replacementRange: NSRange(location: line.location, length: length))
        } else {
            let indent = prefix.prefix(while: \.isWhitespace)
            let next = marker.hasExplicitCheckbox ? "- [ ] " : "- "
            insertText("\n\(indent)\(next)", replacementRange: selection)
        }
    }
}
