import Combine
import Foundation

@MainActor
final class NewIssueViewModel: ObservableObject {
    @Published private(set) var projects: [IssueProject] = []
    @Published private(set) var fields: [IssueField] = []
    @Published private(set) var isLoadingProjects: Bool = false
    @Published private(set) var isLoadingFields: Bool = false
    @Published var selectedProject: IssueProject?

    private weak var container: AppContainer?
    private var didBind = false
    private var loadFieldsTask: Task<Void, Never>?
    private var prefetchedPeopleProjects: Set<String> = []
    private var peopleCache: [String: [IssueFieldOption]] = [:]

    func bind(container: AppContainer) {
        guard !didBind else { return }
        didBind = true
        self.container = container
        Task { await loadProjects() }
    }

    func reloadProjects() async {
        await loadProjects()
    }

    func selectProject(_ project: IssueProject?, composer: IssueComposer) {
        selectedProject = project
        composer.draftProjectID = project?.id ?? ""
        fields = []
        loadFieldsTask?.cancel()
        guard let project else { return }
        loadFieldsTask = Task { await loadFields(for: project, composer: composer) }
    }

    func clearSelectionIfNeeded(for manualID: String) {
        let trimmed = manualID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            selectedProject = nil
            fields = []
            return
        }
        guard let container else { return }
        if let match = projects.first(where: { $0.matches(identifier: trimmed) }) {
            selectProject(match, composer: container.issueComposer)
        } else {
            selectedProject = nil
            fields = []
        }
    }

    func prefetchPeopleIfNeeded() {
        guard let projectID = selectedProject?.id else { return }
        guard !prefetchedPeopleProjects.contains(projectID) else { return }
        prefetchedPeopleProjects.insert(projectID)
        guard let container else { return }

        Task {
            let results = await container.searchPeople(query: nil, projectID: projectID)
            await MainActor.run {
                peopleCache[projectID] = results
                if !results.isEmpty {
                    updateUserFields(with: results, merge: true)
                }
            }
        }
    }

    func searchPeople(query: String, fieldID: String) async {
        guard let projectID = selectedProject?.id else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, let cached = peopleCache[projectID], !cached.isEmpty {
            updateFieldOptions(fieldID: fieldID, options: cached)
            return
        }
        guard let container else { return }
        let results = await container.searchPeople(query: trimmed.isEmpty ? nil : trimmed, projectID: projectID)
        if trimmed.isEmpty {
            peopleCache[projectID] = results
        }
        updateFieldOptions(fieldID: fieldID, options: results)
    }

    func missingRequiredFields(using composer: IssueComposer) -> [IssueField] {
        fields.filter { $0.isRequired && composer.value(for: $0).isEmpty }
    }

    private func loadProjects() async {
        guard let container else { return }
        isLoadingProjects = true
        let loadedProjects = await container.loadProjects().filter { !$0.isArchived }
        projects = loadedProjects
        isLoadingProjects = false

        if selectedProject == nil {
            let draftID = container.issueComposer.draftProjectID
            if !draftID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                selectedProject = loadedProjects.first(where: { $0.matches(identifier: draftID) })
            }
        }

        if let selectedProject {
            await loadFields(for: selectedProject, composer: container.issueComposer)
        }
    }

    private func loadFields(for project: IssueProject, composer: IssueComposer) async {
        guard let container else { return }
        isLoadingFields = true
        fields = []

        let baseFields = await container.loadFields(for: project.id)
        if Task.isCancelled { return }

        let optionsByField = await fetchOptions(for: baseFields, container: container)
        if Task.isCancelled { return }

        var resolved = baseFields
        for index in resolved.indices {
            if let options = optionsByField[resolved[index].id] {
                resolved[index].options = options
            }
        }

        resolved = resolved.sorted { left, right in
            if left.isRequired != right.isRequired {
                return left.isRequired && !right.isRequired
            }
            let leftOrdinal = left.ordinal ?? Int.max
            let rightOrdinal = right.ordinal ?? Int.max
            if leftOrdinal != rightOrdinal {
                return leftOrdinal < rightOrdinal
            }
            return left.displayName.localizedCaseInsensitiveCompare(right.displayName) == .orderedAscending
        }

        fields = resolved
        composer.updateDraftFields(using: resolved)
        applyLegacyDefaults(from: composer, to: resolved)
        isLoadingFields = false

        if resolved.contains(where: { $0.kind == .user }) {
            prefetchPeopleIfNeeded()
        }
    }

    private func fetchOptions(for fields: [IssueField], container: AppContainer) async -> [String: [IssueFieldOption]] {
        var results: [String: [IssueFieldOption]] = [:]
        await withTaskGroup(of: (String, [IssueFieldOption]).self) { group in
            for field in fields {
                guard field.kind.usesOptions, let bundleID = field.bundleID else { continue }
                group.addTask {
                    let options = await container.loadBundleOptions(bundleID: bundleID, kind: field.kind)
                    return (field.id, options)
                }
            }

            for await (fieldID, options) in group {
                results[fieldID] = sortedOptions(options)
            }
        }
        return results
    }

    private func sortedOptions(_ options: [IssueFieldOption]) -> [IssueFieldOption] {
        options.sorted { left, right in
            let leftOrdinal = left.ordinal ?? Int.max
            let rightOrdinal = right.ordinal ?? Int.max
            if leftOrdinal != rightOrdinal {
                return leftOrdinal < rightOrdinal
            }
            return left.displayName.localizedCaseInsensitiveCompare(right.displayName) == .orderedAscending
        }
    }

    private func updateFieldOptions(fieldID: String, options: [IssueFieldOption]) {
        guard let index = fields.firstIndex(where: { $0.id == fieldID }) else { return }
        fields[index].options = options
    }

    private func updateUserFields(with options: [IssueFieldOption], merge: Bool) {
        for index in fields.indices {
            guard fields[index].kind == .user else { continue }
            if merge {
                var combined = fields[index].options
                for option in options where !combined.contains(where: { $0.stableID == option.stableID }) {
                    combined.append(option)
                }
                fields[index].options = sortedOptions(combined)
            } else {
                fields[index].options = sortedOptions(options)
            }
        }
    }

    private func applyLegacyDefaults(from composer: IssueComposer, to fields: [IssueField]) {
        for field in fields {
            guard composer.value(for: field).isEmpty else { continue }
            switch field.normalizedName {
            case "priority":
                if let option = field.options.first(where: { IssuePriority.from(displayName: $0.displayName) == composer.draftPriority }) {
                    composer.setValue(.option(option), for: field)
                }
            case "assignee":
                let trimmed = composer.draftAssigneeID.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    if let option = field.options.first(where: { $0.login?.caseInsensitiveCompare(trimmed) == .orderedSame || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                        composer.setValue(.option(option), for: field)
                    } else {
                        composer.setValue(.string(trimmed), for: field)
                    }
                }
            case "subsystem", "module":
                let trimmed = composer.draftModule.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    composer.setValue(.string(trimmed), for: field)
                }
            default:
                break
            }
        }
    }
}
