import Foundation

actor TodoListMarkdownStore {
    let accountID: UUID?
    private let fileManager: FileManager
    private let directoryURL: URL

    init(accountID: UUID?, fileManager: FileManager = .default, baseDirectory: URL? = nil) {
        self.accountID = accountID
        self.fileManager = fileManager
        let resolvedBaseDirectory: URL
        if let baseDirectory {
            resolvedBaseDirectory = baseDirectory
        } else if let appSupportDirectory = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            resolvedBaseDirectory = appSupportDirectory
        } else {
            resolvedBaseDirectory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        }
        var directory = resolvedBaseDirectory
            .appendingPathComponent("YouTrek", isDirectory: true)
            .appendingPathComponent("TodoLists", isDirectory: true)
        directory.appendPathComponent(accountID?.uuidString ?? "default", isDirectory: true)
        self.directoryURL = directory
    }

    func listDocuments() throws -> [TodoListDocument] {
        try ensureDirectoryExists()
        let fileURLs = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        let markdownURLs = fileURLs.filter { $0.pathExtension.lowercased() == "md" }
        let documents = markdownURLs.compactMap { document(from: $0) }
        return documents.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    func createDocument(named name: String, body: String = "") throws -> TodoListDocument {
        try ensureDirectoryExists()
        let id = UUID()
        let fileURL = documentURL(for: id)
        let markdown = "# \(name)\n\n\(body)"
        try markdown.write(to: fileURL, atomically: true, encoding: .utf8)
        guard let document = document(from: fileURL) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return document
    }

    func renameDocument(id: UUID, to name: String) throws {
        let markdown = (try? loadMarkdown(id: id)) ?? ""
        let updated = replacingTopLevelTitle(in: markdown, with: name)
        try saveMarkdown(id: id, markdown: updated)
    }

    func deleteDocument(id: UUID) throws {
        let fileURL = documentURL(for: id)
        if fileManager.fileExists(atPath: fileURL.path) {
            try fileManager.removeItem(at: fileURL)
        }
        let attachmentsDirectory = attachmentsDirectoryURL(for: id)
        if fileManager.fileExists(atPath: attachmentsDirectory.path) {
            try fileManager.removeItem(at: attachmentsDirectory)
        }
    }

    func loadMarkdown(id: UUID) throws -> String {
        let fileURL = documentURL(for: id)
        guard fileManager.fileExists(atPath: fileURL.path) else { return "" }
        return try String(contentsOf: fileURL, encoding: .utf8)
    }

    func saveMarkdown(id: UUID, markdown: String) throws {
        try ensureDirectoryExists()
        let fileURL = documentURL(for: id)
        try markdown.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    func saveImageAttachment(id: UUID, data: Data, preferredFileExtension: String) throws -> String {
        try ensureDirectoryExists()
        let extensionValue = normalizedAttachmentFileExtension(preferredFileExtension)
        let fileName = "\(UUID().uuidString).\(extensionValue)"
        let attachmentsDirectory = attachmentsDirectoryURL(for: id)
        if !fileManager.fileExists(atPath: attachmentsDirectory.path) {
            try fileManager.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)
        }
        let fileURL = attachmentsDirectory.appendingPathComponent(fileName, isDirectory: false)
        try data.write(to: fileURL, options: .atomic)
        return fileName
    }

    func loadImageAttachment(id: UUID, reference: String) throws -> Data? {
        let normalizedReference = normalizedAttachmentReference(reference)
        guard !normalizedReference.isEmpty else { return nil }
        let fileURL = attachmentsDirectoryURL(for: id).appendingPathComponent(normalizedReference, isDirectory: false)
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        return try Data(contentsOf: fileURL)
    }

    nonisolated func documentURL(for id: UUID) -> URL {
        directoryURL.appendingPathComponent("\(id.uuidString).md", isDirectory: false)
    }

    nonisolated func documentID(for url: URL) -> UUID? {
        guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
              documentURL(for: id).standardizedFileURL == url.standardizedFileURL else { return nil }
        return id
    }

    private func attachmentsDirectoryURL(for id: UUID) -> URL {
        directoryURL.appendingPathComponent("\(id.uuidString).assets", isDirectory: true)
    }

    private func ensureDirectoryExists() throws {
        if !fileManager.fileExists(atPath: directoryURL.path) {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
    }

    private func document(from url: URL) -> TodoListDocument? {
        let baseName = url.deletingPathExtension().lastPathComponent
        guard let id = UUID(uuidString: baseName) else { return nil }
        let markdown = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let name = Self.parsedName(from: markdown, fallbackID: id)
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        let updatedAt = values?.contentModificationDate ?? Date.distantPast
        return TodoListDocument(id: id, name: name, fileName: url.lastPathComponent, updatedAt: updatedAt)
    }

    static func parsedName(from markdown: String, fallbackID: UUID) -> String {
        let lines = markdown.split(whereSeparator: \.isNewline)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("#") {
                let title = trimmed.drop { $0 == "#" || $0.isWhitespace }.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty {
                    return title
                }
            }
            break
        }
        return "Todo \(fallbackID.uuidString.prefix(4))"
    }

    private func replacingTopLevelTitle(in markdown: String, with name: String) -> String {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedName.isEmpty else { return markdown }
        var lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for index in lines.indices {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                continue
            }
            if trimmed.hasPrefix("#") {
                lines[index] = "# \(normalizedName)"
                return lines.joined(separator: "\n")
            }
            break
        }
        if markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "# \(normalizedName)\n\n"
        }
        return "# \(normalizedName)\n\n\(markdown)"
    }

    private func normalizedAttachmentReference(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let raw: String
        if trimmed.hasPrefix("todo-attachment://") {
            raw = String(trimmed.dropFirst("todo-attachment://".count))
        } else if trimmed.hasPrefix("todo-attachment:") {
            raw = String(trimmed.dropFirst("todo-attachment:".count))
        } else {
            raw = trimmed
        }
        let cleaned = raw.replacingOccurrences(of: "\\", with: "/")
        return cleaned.split(separator: "/").last.map(String.init) ?? cleaned
    }

    private func normalizedAttachmentFileExtension(_ raw: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789")
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .filter { allowed.contains($0) }
        return normalized.isEmpty ? "png" : normalized
    }
}
