import Combine
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

struct IssueAIAssistContext: Sendable, Equatable {
    let projectName: String?
    let projectID: String?
    let currentTitle: String
    let currentDescription: String
    let availableFields: [String]
    let availablePriorities: [String]
}

enum IssueAIAssistAvailability: Equatable {
    case checking
    case available
    case unavailable(String)
}

struct IssueAISuggestion: Equatable, Sendable {
    var title: String?
    var summary: String?
    var description: String?
    var acceptanceCriteria: [String]?
    var priority: String?
    var assignee: String?

    var trimmedTitle: String? { title?.trimmedNonEmpty }
    var trimmedSummary: String? { summary?.trimmedNonEmpty }
    var trimmedDescription: String? { description?.trimmedNonEmpty }
    var trimmedPriority: String? { priority?.trimmedNonEmpty }
    var trimmedAssignee: String? { assignee?.trimmedNonEmpty }

    var normalizedAcceptanceCriteria: [String] {
        let trimmed = (acceptanceCriteria ?? []).compactMap { $0.trimmedNonEmpty }
        var unique: [String] = []
        for item in trimmed where !unique.contains(item) {
            unique.append(item)
        }
        return unique
    }

    func formattedAcceptanceCriteria() -> String? {
        let items = normalizedAcceptanceCriteria
        guard !items.isEmpty else { return nil }
        let bullets = items.map { "• \($0)" }.joined(separator: "\n")
        return bullets
    }

    func composedDescription(base: String?) -> String? {
        let baseText = base?.trimmedNonEmpty
        guard let criteria = formattedAcceptanceCriteria() else { return baseText }
        if let baseText {
            return "\(baseText)\n\nAcceptance Criteria:\n\(criteria)"
        }
        return "Acceptance Criteria:\n\(criteria)"
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
private struct IssueAISuggestionSchema: Sendable {
    var title: String?
    var summary: String?
    var description: String?
    var acceptanceCriteria: [String]?
    var priority: String?
    var assignee: String?
}
#endif

@MainActor
final class IssueAIAssistViewModel: ObservableObject {
    @Published var promptText: String = ""
    @Published private(set) var availability: IssueAIAssistAvailability = .checking
    @Published private(set) var isGenerating: Bool = false
    @Published private(set) var suggestion: IssueAISuggestion?
    @Published private(set) var errorMessage: String?

    private var generationTask: Task<Void, Never>?

    init() {
        refreshAvailability()
    }

    func refreshAvailability() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let availability = SystemLanguageModel.default.availability
            switch availability {
            case .available:
                self.availability = .available
            case .unavailable(let reason):
                self.availability = .unavailable(Self.unavailableMessage(for: reason))
            }
        } else {
            availability = .unavailable("AI Assist requires macOS 26 or later.")
        }
        #else
        availability = .unavailable("AI Assist is unavailable on this build.")
        #endif
    }

    func canGenerate(context: IssueAIAssistContext) -> Bool {
        guard availability == .available, !isGenerating else { return false }
        let draft = promptText.trimmedNonEmpty
        let existingTitle = context.currentTitle.trimmedNonEmpty
        let existingDescription = context.currentDescription.trimmedNonEmpty
        return draft != nil || existingTitle != nil || existingDescription != nil
    }

    func generate(context: IssueAIAssistContext) {
        guard canGenerate(context: context) else { return }
        errorMessage = nil
        suggestion = nil
        isGenerating = true

        let prompt = buildPrompt(context: context)
        generationTask?.cancel()
        generationTask = Task.detached(priority: .userInitiated) { [prompt] in
            do {
                let suggestion = try await IssueAIAssistViewModel.generateSuggestion(prompt: prompt)
                if Task.isCancelled { return }
                await MainActor.run {
                    self.suggestion = suggestion
                    self.isGenerating = false
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isGenerating = false
                }
            }
        }
    }

    func cancelGeneration() {
        generationTask?.cancel()
        generationTask = nil
        isGenerating = false
    }

    func applySuggestion(_ suggestion: IssueAISuggestion, to composer: IssueComposer) {
        if let title = suggestion.trimmedTitle {
            composer.draftTitle = title
        }

        if let description = suggestion.composedDescription(base: suggestion.trimmedDescription ?? suggestion.trimmedSummary) {
            composer.draftDescription = description
        }

        if let priority = suggestion.trimmedPriority, let resolved = IssuePriority.from(displayName: priority) {
            composer.draftPriority = resolved
        }

        if let assignee = suggestion.trimmedAssignee {
            composer.draftAssigneeID = assignee
        }
    }

    private func buildPrompt(context: IssueAIAssistContext) -> String {
        var lines: [String] = []
        let separator = ", "
        lines.append("Draft notes:")
        lines.append(promptText.trimmedNonEmpty ?? "N/A")

        if let projectName = context.projectName?.trimmedNonEmpty {
            lines.append("Project: \(projectName)")
        }
        if let title = context.currentTitle.trimmedNonEmpty {
            lines.append("Current title: \(title)")
        }
        if let description = context.currentDescription.trimmedNonEmpty {
            lines.append("Current description: \(description)")
        }

        let priorities = context.availablePriorities.map { $0.trimmedNonEmpty ?? "" }.filter { !$0.isEmpty }
        if !priorities.isEmpty {
            lines.append("Allowed priorities: \(priorities.joined(separator: separator))")
        }

        let fields = context.availableFields.map { $0.trimmedNonEmpty ?? "" }.filter { !$0.isEmpty }
        if !fields.isEmpty {
            let limited = Array(fields.prefix(12))
            lines.append("Known fields: \(limited.joined(separator: separator))")
        }

        lines.append("Return only information supported by the schema; omit fields you cannot infer.")
        return lines.joined(separator: "\n")
    }

    private static func generateSuggestion(prompt: String) async throws -> IssueAISuggestion {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                break
            case .unavailable(let reason):
                throw IssueAIAssistError(message: unavailableMessage(for: reason))
            }

            let session = LanguageModelSession(model: model) {
                "You help draft YouTrack issues. Be concise, factual, and avoid inventing details."
                "Use the provided schema and omit fields you cannot infer."
            }
            let promptValue = Prompt(prompt)
            let response = try await session.respond(to: promptValue, generating: IssueAISuggestionSchema.self, includeSchemaInPrompt: true)
            return IssueAISuggestion(
                title: response.content.title,
                summary: response.content.summary,
                description: response.content.description,
                acceptanceCriteria: response.content.acceptanceCriteria,
                priority: response.content.priority,
                assignee: response.content.assignee
            )
        }
        #endif
        throw IssueAIAssistError(message: "AI Assist is unavailable on this system.")
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func unavailableMessage(for reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .deviceNotEligible:
            return "This Mac is not eligible for Apple Intelligence."
        case .appleIntelligenceNotEnabled:
            return "Apple Intelligence is disabled. Enable it in System Settings to use AI Assist."
        case .modelNotReady:
            return "Apple Intelligence is still preparing the model. Try again shortly."
        @unknown default:
            return "Apple Intelligence is unavailable right now."
        }
    }
    #else
    private static func unavailableMessage(for _: Never) -> String {
        "AI Assist is unavailable on this build."
    }
    #endif
}

struct IssueAIAssistError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

private extension String {
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
