import Foundation

enum MarkdownDisplayTextRenderer {
    private static let markdownParsingOptions = AttributedString.MarkdownParsingOptions(
        interpretedSyntax: .full,
        failurePolicy: .returnPartiallyParsedIfPossible
    )

    static func segments(from text: String) -> [MarkdownSegment] {
        let normalizedText = normalizeLineEndings(in: text)
        let lines = normalizedText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var segments: [MarkdownSegment] = []
        var markdownLines: [String] = []
        var codeLines: [String] = []
        var currentLanguage: String?
        var inCodeBlock = false

        func flushMarkdown() {
            guard !markdownLines.isEmpty else { return }
            segments.append(.markdown(markdownLines.joined(separator: "\n")))
            markdownLines.removeAll(keepingCapacity: true)
        }

        func flushCodeBlock() {
            segments.append(.codeBlock(codeLines.joined(separator: "\n"), language: currentLanguage))
            codeLines.removeAll(keepingCapacity: true)
            currentLanguage = nil
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    flushCodeBlock()
                    inCodeBlock = false
                } else {
                    flushMarkdown()
                    let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
                    currentLanguage = language.isEmpty ? nil : String(language)
                    inCodeBlock = true
                }
                continue
            }

            if inCodeBlock {
                codeLines.append(line)
            } else {
                markdownLines.append(line)
            }
        }

        if inCodeBlock {
            flushCodeBlock()
        } else {
            flushMarkdown()
        }

        return segments
    }

    static func preparedMarkdown(for text: String) -> String {
        let normalizedText = normalizeLineEndings(in: text)
        var lines = normalizedText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var inCodeBlock = false
        for index in lines.indices {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: CharacterSet.whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }
            guard !inCodeBlock else { continue }

            var updated = replacingChecklistMarker(in: line)
            let isCurrentEmpty = trimmed.isEmpty
            let nextIsEmpty: Bool
            if index + 1 < lines.count {
                nextIsEmpty = lines[index + 1].trimmingCharacters(in: CharacterSet.whitespaces).isEmpty
            } else {
                nextIsEmpty = true
            }
            if !isCurrentEmpty && !nextIsEmpty {
                updated += "  "
            }
            lines[index] = updated
        }
        return lines.joined(separator: "\n")
    }

    private final class CachedAttributedMarkdown {
        let value: AttributedString?
        init(value: AttributedString?) { self.value = value }
    }

    // Parsing can require one AttributedString(markdown:) call per line.
    nonisolated(unsafe) private static let attributedMarkdownCache: NSCache<NSString, CachedAttributedMarkdown> = {
        let cache = NSCache<NSString, CachedAttributedMarkdown>()
        cache.countLimit = 256
        return cache
    }()

    static func attributedMarkdown(for text: String) -> AttributedString? {
        let key = text as NSString
        if let cached = attributedMarkdownCache.object(forKey: key) {
            return cached.value
        }
        let parsed = parseAttributedMarkdown(for: text)
        attributedMarkdownCache.setObject(CachedAttributedMarkdown(value: parsed), forKey: key)
        return parsed
    }

    private static func parseAttributedMarkdown(for text: String) -> AttributedString? {
        let prepared = preparedMarkdown(for: text)
        guard let attributed = try? AttributedString(
            markdown: prepared,
            options: markdownParsingOptions
        ) else {
            return nil
        }

        guard renderedLineBreakCount(in: attributed) < sourceLineBreakCount(in: prepared) else {
            return attributed
        }
        return linePreservingAttributedMarkdown(for: prepared) ?? attributed
    }

    static func normalizeLineEndings(in text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func linePreservingAttributedMarkdown(for preparedMarkdown: String) -> AttributedString? {
        let lines = normalizeLineEndings(in: preparedMarkdown)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        guard !lines.isEmpty else { return AttributedString("") }

        var result = AttributedString("")
        for index in lines.indices {
            if !lines[index].isEmpty {
                let line = (try? AttributedString(
                    markdown: lines[index],
                    options: markdownParsingOptions
                )) ?? AttributedString(lines[index])
                result.append(line)
            }
            if index < lines.index(before: lines.endIndex) {
                result.append(AttributedString("\n"))
            }
        }
        return result
    }

    private static func sourceLineBreakCount(in text: String) -> Int {
        text.reduce(0) { count, character in
            character == "\n" ? count + 1 : count
        }
    }

    private static func renderedLineBreakCount(in attributed: AttributedString) -> Int {
        attributed.characters.reduce(0) { count, character in
            character == "\n" ? count + 1 : count
        }
    }

    private static func replacingChecklistMarker(in line: String) -> String {
        var index = line.startIndex
        while index < line.endIndex, line[index].isWhitespace {
            index = line.index(after: index)
        }
        guard index < line.endIndex else { return line }
        let bulletIndex = index
        let bullet = line[bulletIndex]
        guard bullet == "-" || bullet == "*" || bullet == "+" else { return line }

        var cursor = line.index(after: bulletIndex)
        while cursor < line.endIndex, line[cursor].isWhitespace {
            cursor = line.index(after: cursor)
        }
        guard cursor < line.endIndex, line[cursor] == "[" else { return line }
        let stateIndex = line.index(after: cursor)
        guard stateIndex < line.endIndex else { return line }
        let stateChar = line[stateIndex]
        let closeIndex = line.index(after: stateIndex)
        guard closeIndex < line.endIndex, line[closeIndex] == "]" else { return line }

        let symbol = (stateChar == "x" || stateChar == "X") ? "☑" : "☐"
        var contentStart = line.index(after: closeIndex)
        while contentStart < line.endIndex, line[contentStart].isWhitespace {
            contentStart = line.index(after: contentStart)
        }

        let prefix = line[..<bulletIndex]
        if contentStart < line.endIndex {
            let rest = line[contentStart...]
            return "\(prefix)\(symbol) \(rest)"
        }
        return "\(prefix)\(symbol)"
    }
}

enum MarkdownImageFragment: Equatable {
    case text(String)
    case image(MarkdownImageMatch)
}

struct MarkdownImageMatch: Equatable {
    let altText: String
    let source: String
    let displayOptions: MarkdownImageDisplayOptions

    init(
        altText: String,
        source: String,
        displayOptions: MarkdownImageDisplayOptions = MarkdownImageDisplayOptions()
    ) {
        self.altText = altText
        self.source = source
        self.displayOptions = displayOptions
    }
}

struct MarkdownImageDisplayOptions: Equatable {
    var width: MarkdownImageDimension?
    var height: CGFloat?
}

enum MarkdownImageDimension: Equatable {
    case percent(CGFloat)
    case points(CGFloat)
}

enum MarkdownImageMarkdownParser {
    private static let imagePattern = #"!\[([^\]\n]*)\]\(([^)\n]+)\)(?:[ \t]*\{([^}\n]+)\})?"#
    private static let regex = try? NSRegularExpression(pattern: imagePattern)

    static func fragments(in markdown: String) -> [MarkdownImageFragment] {
        guard let regex else { return [.text(markdown)] }
        let nsText = markdown as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: markdown, range: fullRange)
        guard !matches.isEmpty else { return [.text(markdown)] }

        var fragments: [MarkdownImageFragment] = []
        var cursor = 0
        for match in matches {
            guard match.numberOfRanges > 2 else { continue }
            let wholeRange = match.range(at: 0)
            let altRange = match.range(at: 1)
            let sourceRange = match.range(at: 2)
            let attributesRange = match.numberOfRanges > 3 ? match.range(at: 3) : NSRange(location: NSNotFound, length: 0)
            guard wholeRange.location != NSNotFound,
                  altRange.location != NSNotFound,
                  sourceRange.location != NSNotFound,
                  NSMaxRange(wholeRange) <= nsText.length,
                  NSMaxRange(altRange) <= nsText.length,
                  NSMaxRange(sourceRange) <= nsText.length
            else {
                continue
            }

            if wholeRange.location > cursor {
                let textRange = NSRange(location: cursor, length: wholeRange.location - cursor)
                fragments.append(.text(nsText.substring(with: textRange)))
            }

            let alt = nsText.substring(with: altRange)
            let source = nsText.substring(with: sourceRange)
            let attributes: String?
            if attributesRange.location != NSNotFound,
               NSMaxRange(attributesRange) <= nsText.length {
                attributes = nsText.substring(with: attributesRange)
            } else {
                attributes = nil
            }
            fragments.append(.image(MarkdownImageMatch(
                altText: alt,
                source: source,
                displayOptions: displayOptions(from: attributes)
            )))

            cursor = NSMaxRange(wholeRange)
        }

        if cursor < nsText.length {
            let tailRange = NSRange(location: cursor, length: nsText.length - cursor)
            fragments.append(.text(nsText.substring(with: tailRange)))
        }

        return fragments.isEmpty ? [.text(markdown)] : fragments
    }

    private static func displayOptions(from attributes: String?) -> MarkdownImageDisplayOptions {
        guard let attributes else { return MarkdownImageDisplayOptions() }
        var options = MarkdownImageDisplayOptions()
        let pairs = attributes
            .split { character in
                character == "," || character == ";" || character.isWhitespace
            }
            .map(String.init)

        for pair in pairs {
            let separator = pair.firstIndex(of: "=") ?? pair.firstIndex(of: ":")
            guard let separator else { continue }
            let key = pair[..<separator]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let rawValue = pair[pair.index(after: separator)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))

            switch key {
            case "width":
                options.width = dimension(from: rawValue)
            case "height":
                if case .points(let points) = dimension(from: rawValue) {
                    options.height = points
                }
            default:
                continue
            }
        }
        return options
    }

    private static func dimension(from value: String) -> MarkdownImageDimension? {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("%") {
            trimmed.removeLast()
            guard let percent = Double(trimmed), percent > 0 else { return nil }
            return .percent(CGFloat(min(percent, 100)) / 100.0)
        }
        if trimmed.lowercased().hasSuffix("px") {
            trimmed.removeLast(2)
        }
        guard let points = Double(trimmed), points > 0 else { return nil }
        return .points(CGFloat(points))
    }
}

enum MarkdownImageSource: Equatable {
    case inlineData(Data)
    case remote(URL)
    case file(URL)
    case unsupported
}

enum MarkdownImageSourceResolver {
    static func resolve(source raw: String, baseURL: URL?, attachments: [IssueAttachment] = []) -> MarkdownImageSource {
        let trimmed = normalizeSource(raw)
        guard !trimmed.isEmpty else { return .unsupported }

        if trimmed.lowercased().hasPrefix("data:image/"), let data = decodeDataURL(trimmed) {
            return .inlineData(data)
        }

        if let attachmentURL = matchingAttachmentURL(for: trimmed, attachments: attachments) {
            return imageSource(for: attachmentURL)
        }

        let candidateBases = candidateURLs(from: baseURL)
        for candidateBase in candidateBases {
            if let resolvedURL = resolveURL(trimmed, relativeTo: candidateBase) {
                return imageSource(for: resolvedURL)
            }
        }
        return .unsupported
    }

    private static func normalizeSource(_ value: String) -> String {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return trimmed
        }

        if trimmed.hasPrefix("<"), trimmed.hasSuffix(">"), trimmed.count >= 2 {
            trimmed.removeFirst()
            trimmed.removeLast()
            return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""), trimmed.count >= 2 {
            trimmed.removeFirst()
            trimmed.removeLast()
            return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if trimmed.hasPrefix("'") && trimmed.hasSuffix("'"), trimmed.count >= 2 {
            trimmed.removeFirst()
            trimmed.removeLast()
            return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let hasWhitespace = trimmed.contains { $0.isWhitespace }
        if hasWhitespace, let firstSpace = trimmed.firstIndex(where: { $0.isWhitespace }) {
            trimmed = String(trimmed[..<firstSpace]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return trimmed
    }

    private static func matchingAttachmentURL(for source: String, attachments: [IssueAttachment]) -> URL? {
        let normalized = normalizedComparableSource(source)
        guard !normalized.isEmpty else { return nil }
        for attachment in attachments where attachment.isImage {
            guard let url = attachment.url else { continue }
            let candidates = [
                attachment.name,
                url.lastPathComponent,
                url.deletingPathExtension().lastPathComponent,
                url.absoluteString
            ]
            if candidates.contains(where: { normalizedComparableSource($0) == normalized }) {
                return url
            }
        }
        return nil
    }

    private static func normalizedComparableSource(_ value: String) -> String {
        let decoded = value.removingPercentEncoding ?? value
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastPathComponent = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        return lastPathComponent.lowercased()
    }

    private static func resolveURL(_ value: String, relativeTo baseURL: URL?) -> URL? {
        if let resolved = URL(string: value, relativeTo: baseURL)?.absoluteURL, isHTTPOrFile(resolved) {
            return resolved
        }

        let urlAllowed = CharacterSet.urlQueryAllowed.union(.urlPathAllowed)
        if let encoded = value.addingPercentEncoding(withAllowedCharacters: urlAllowed),
           let resolved = URL(string: encoded, relativeTo: baseURL)?.absoluteURL,
           isHTTPOrFile(resolved) {
            return resolved
        }

        return nil
    }

    private static func isHTTPOrFile(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https" || scheme == "file"
    }

    private static func imageSource(for url: URL) -> MarkdownImageSource {
        switch url.scheme?.lowercased() {
        case "http", "https":
            return .remote(url)
        case "file":
            return .file(url)
        default:
            return .unsupported
        }
    }

    private static func candidateURLs(from baseURL: URL?) -> [URL?] {
        guard let baseURL else { return [nil] }
        var candidates: [URL] = [baseURL]
        let parent = baseURL.deletingLastPathComponent()
        if parent != baseURL {
            candidates.append(parent)
        }
        let grandparent = parent.deletingLastPathComponent()
        if grandparent != parent {
            candidates.append(grandparent)
        }
        return candidates.map { $0 as URL? }
    }

    private static func decodeDataURL(_ value: String) -> Data? {
        guard let separatorRange = value.range(of: ",") else { return nil }
        let metadata = value[..<separatorRange.lowerBound].lowercased()
        guard metadata.hasPrefix("data:image/"), metadata.contains(";base64") else { return nil }

        let payload = String(value[separatorRange.upperBound...])
        let decodedPayload = payload.removingPercentEncoding ?? payload
        return Data(base64Encoded: decodedPayload, options: [.ignoreUnknownCharacters])
    }
}

enum MarkdownSegment: Equatable {
    case markdown(String)
    case codeBlock(String, language: String?)
}

enum MarkdownClipboardImageEncoder {
    static func markdownSnippet(forPNGData data: Data) -> String {
        let base64 = data.base64EncodedString()
        return "![Pasted image](data:image/png;base64,\(base64))"
    }
}
