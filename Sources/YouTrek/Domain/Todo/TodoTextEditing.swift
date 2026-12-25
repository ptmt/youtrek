import Foundation

/// A single replacement in the editor's backing Markdown. Both text systems use UTF-16 offsets.
struct TodoTextEdit: Equatable {
    let range: NSRange
    let replacement: String
}

extension TodoChecklistMarkerMatch {
    var contentRange: NSRange {
        let start = NSMaxRange(markerRange)
        return NSRange(location: start, length: NSMaxRange(lineRange) - start)
    }

    func taskText(in text: NSString) -> String {
        text.substring(with: contentRange).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func checkboxRange(in text: NSString) -> NSRange {
        let start = stateRange.location - 1
        if start >= 2, text.substring(with: NSRange(location: start - 2, length: 2)) == "- " {
            return NSRange(location: start - 2, length: 5)
        }
        return NSRange(location: start, length: 3)
    }

    var toggleEdit: TodoTextEdit {
        if hasExplicitCheckbox { return TodoTextEdit(range: stateRange, replacement: isChecked ? " " : "x") }
        return TodoTextEdit(range: NSRange(location: NSMaxRange(markerRange), length: 0), replacement: "[x] ")
    }
}

struct TodoTextEditing {
    let text: NSString
    let markers: [TodoChecklistMarkerMatch]
    let selection: NSRange

    var newline: TodoTextEdit? {
        guard selection.length == 0 else { return nil }
        let line = text.lineRange(for: selection)
        if line.location == 0, text.hasPrefix("# "), text.substring(from: selection.location) == "\n\n- [ ] " {
            return TodoTextEdit(range: NSRange(location: text.length, length: 0), replacement: "")
        }
        guard let marker = markers.first(where: { $0.lineRange.location == line.location }),
              selection.location >= NSMaxRange(marker.markerRange) else { return nil }
        let prefix = text.substring(with: marker.markerRange)
        guard prefix.trimmingCharacters(in: .whitespaces).hasPrefix("-") else { return nil }
        if marker.taskText(in: text).isEmpty {
            let length = text.substring(with: line).trimmingCharacters(in: .newlines).utf16.count
            return TodoTextEdit(range: NSRange(location: line.location, length: length), replacement: "")
        }
        let indent = prefix.prefix(while: \.isWhitespace)
        let next = marker.hasExplicitCheckbox ? "- [ ] " : "- "
        return TodoTextEdit(range: selection, replacement: "\n\(indent)\(next)")
    }

    var deleteMarker: TodoTextEdit? {
        guard selection.length == 0 else { return nil }
        for marker in markers where marker.hasExplicitCheckbox {
            let end = NSMaxRange(marker.markerRange)
            if selection.location == end || (selection.location == end + 1 && text.character(at: end) == 32) {
                let start = marker.checkboxRange(in: text).location
                return TodoTextEdit(range: NSRange(location: start, length: selection.location - start), replacement: "")
            }
        }
        return nil
    }

    func pasteIssues(_ value: String) -> TodoTextEdit {
        let line = text.lineRange(for: selection)
        let before = text.substring(with: NSRange(location: line.location, length: selection.location - line.location))
        let after = text.substring(with: NSRange(location: NSMaxRange(selection), length: NSMaxRange(line) - NSMaxRange(selection)))
        let indent = before.prefix { $0 == " " || $0 == "\t" }
        let emptyLine = before == indent && after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let prefix = emptyLine ? "- [ ] " : ""
        let tasks = value.components(separatedBy: "\n").joined(separator: "\n\(indent)- [ ] ")
        return TodoTextEdit(range: selection, replacement: prefix + tasks)
    }

    // Leave the checkbox, spacing and line ending outside the replacement.
    var issueSelection: (range: NSRange, title: String)? {
        guard selection.length > 0, NSMaxRange(selection) <= text.length else { return nil }
        let trimmed = text.substring(with: selection).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .newlines) == nil else { return nil }
        var range = text.range(of: trimmed, options: .literal, range: selection)
        if let marker = markers.first(where: { NSLocationInRange(range.location, $0.markerRange) }) {
            range = NSIntersectionRange(range, marker.contentRange)
            guard range.length > 0 else { return nil }
        }
        let title = text.substring(with: range).trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        range = text.range(of: title, options: .literal, range: range)
        guard range.location != NSNotFound else { return nil }
        return (range, title)
    }
}
