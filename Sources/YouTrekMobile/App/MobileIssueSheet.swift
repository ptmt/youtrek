import SwiftUI

struct MobileIssueSheet: View {
    let accounts: TodoAccounts
    let created: (TodoAccount, IssuePreview) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var accountID: UUID?
    @State private var title: String
    @State private var projects: [IssueProject] = []
    @State private var projectID: String?
    @State private var submitting = false
    @State private var message: String?
    @State private var attempt = UUID()

    init(accounts: TodoAccounts, title: String, created: @escaping (TodoAccount, IssuePreview) -> Void) {
        self.accounts = accounts
        self.created = created
        _title = State(initialValue: title)
        _accountID = State(initialValue: accounts.account(accounts.defaultID)?.id ?? accounts.all.first?.id)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Summary", text: $title, axis: .vertical)
                    Picker("Account", selection: $accountID) {
                        ForEach(accounts.all, id: \.id) { Text($0.label).tag(Optional($0.id)) }
                    }
                    if !projects.isEmpty {
                        Picker("Project", selection: $projectID) {
                            Text("Choose a project").tag(nil as String?)
                            ForEach(projects) { Text($0.displayName).tag(Optional($0.id)) }
                        }
                    } else if message == nil {
                        ProgressView("Loading projects…")
                    }
                } footer: {
                    Text("The issue ID will replace the selection in your list.")
                }
                if let message {
                    Text(message).foregroundStyle(.red)
                    if projects.isEmpty { Button("Retry") { attempt = UUID() } }
                }
            }
            .disabled(submitting)
            .navigationTitle("Create Issue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(submitting) }
                ToolbarItem(placement: .confirmationAction) {
                    if submitting { ProgressView() }
                    else {
                        Button("Create", action: submit)
                            .disabled(projectID == nil || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(submitting)
        .task(id: [accountID, attempt]) {
            projects = []
            projectID = nil
            message = nil
            guard let account = accounts.account(accountID) else { return }
            do {
                let active = try await account.lookup.projects().filter { !$0.isArchived }
                guard !Task.isCancelled else { return }
                projects = active
                if active.isEmpty { message = "No active projects. Check your project access." }
                let last = UserDefaults.standard.string(forKey: "YouTrek.LastProject." + account.id.uuidString)
                projectID = active.count == 1 ? active.first?.id : active.first { $0.id == last }?.id
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private func submit() {
        guard !submitting, let account = accounts.account(accountID), let projectID else { return }
        submitting = true
        Task {
            do {
                let issue = try await account.lookup.create(projectID, title.trimmingCharacters(in: .whitespacesAndNewlines))
                UserDefaults.standard.set(projectID, forKey: "YouTrek.LastProject." + account.id.uuidString)
                dismiss()
                created(account, issue)
            } catch {
                submitting = false
                if case YouTrackAPIError.http(let code, _) = error, (400..<500).contains(code) {
                    message = error.localizedDescription
                } else {
                    message = "Couldn’t confirm creation. Check YouTrack before retrying to avoid a duplicate."
                }
            }
        }
    }
}
