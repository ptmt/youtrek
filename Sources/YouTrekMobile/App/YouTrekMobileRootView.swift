import SwiftUI
import UniformTypeIdentifiers

struct YouTrekMobileRootView: View {
    private enum Sheet: String, Identifiable {
        case account, issues, boards, newIssue
        var id: String { rawValue }
    }

    @StateObject private var bootstrap = YouTrekMobileBootstrap()
    @StateObject private var library = MobileTodoLibrary()
    @State private var editor = MobileTodoTextView(frame: .zero, textContainer: nil)
    @Environment(\.scenePhase) private var phase
    @State private var sheet: Sheet?
    @State private var selection: MobileIssueSelection?
    @State private var progress = ""
    @State private var canCreate = false
    @State private var importing = false
    @State private var exporting = false
    @State private var accountVersion = UUID()
    @State private var pendingURL: URL?
    @State private var uninsertedID: String?

    private var accounts: TodoAccounts {
        TodoAccounts(all: bootstrap.accounts.all, defaultID: library.defaultID)
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                header
                Divider()
                if library.document != nil {
                    MobileTodoEditor(editor: editor, accounts: accounts, version: accountVersion)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(!library.opening)
                    MobileSmartAreas(accounts: accounts, key: library.settingsKey,
                                     limit: geometry.size.height * 0.5, insert: editor.appendIssues) {
                        sheet = .account
                    }
                    .id(library.settingsKey + accountVersion.uuidString)
                    .disabled(library.opening)
                } else {
                    Spacer()
                    if library.opening { ProgressView() }
                    else { Button("Open List") { Task { await library.configure(bootstrap.accounts) } } }
                    Spacer()
                }
            }
        }
        .onAppear {
            editor.onEdit = library.edit
            editor.onSummary = { [progress = $progress, canCreate = $canCreate] value, available in
                progress.wrappedValue = value
                canCreate.wrappedValue = available
            }
            editor.onCreate = { [selection = $selection] in selection.wrappedValue = $0 }
        }
        .task(id: accountVersion) { await library.configure(bootstrap.accounts) }
        .onReceive(bootstrap.$accounts.dropFirst()) { _ in accountVersion = UUID() }
        .onChange(of: library.revision) {
            guard let document = library.document else { return }
            editor.display(document.markdown, revision: library.revision, selectTitle: library.selectTitle)
        }
        .onChange(of: library.opening) {
            if library.opening { editor.resignFirstResponder() }
            editor.isEditable = !library.opening
            if !library.opening, let url = pendingURL {
                open(url)
            } else if !library.opening, library.selectTitle {
                editor.becomeFirstResponder()
            }
        }
        .onChange(of: phase) {
            if phase == .active { Task { await library.refresh() } }
            else { library.save() }
        }
        .onOpenURL { url in
            if url.isFileURL { open(url) }
            else { bootstrap.handleOpenURL(url) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.todoMarkdown]) { result in
            do { open(try result.get()) } catch { library.errorMessage = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, document: MarkdownCopy(library.document?.markdown ?? ""),
                      contentType: .todoMarkdown, defaultFilename: library.title) { result in
            if case .failure(let error) = result { library.errorMessage = error.localizedDescription }
        }
        .sheet(item: $sheet) { destination in
            Group {
                switch destination {
                case .account: YouTrekMobileSetupView(bootstrap: bootstrap)
                case .issues: MobileIssuesTabView(bootstrap: bootstrap)
                case .boards: MobileBoardsTabView(bootstrap: bootstrap)
                case .newIssue: MobileNewIssueTabView(bootstrap: bootstrap)
                }
            }
            .task {
                if destination == .issues || destination == .boards { await bootstrap.refresh() }
            }
            .onChange(of: bootstrap.isSignedIn) { if !bootstrap.isSignedIn { sheet = nil } }
        }
        .sheet(item: $selection) { selected in
            MobileIssueSheet(accounts: accounts, title: selected.title) { account, issue in
                if !editor.replaceSelection(selected, with: issue, account: account) {
                    uninsertedID = "\(account.alias):\(issue.readableID)"
                }
            }
        }
        .alert("Issue Created", isPresented: Binding(get: { uninsertedID != nil },
                                                     set: { if !$0 { uninsertedID = nil } }),
               presenting: uninsertedID) { id in
            Button("Copy ID") { UIPasteboard.general.string = id }
            Button("OK", role: .cancel) {}
        } message: { id in
            Text("Created \(id). The list changed, so the selection was left untouched.")
        }
        .alert("YouTrek", isPresented: Binding(get: { library.errorMessage != nil },
                                               set: { if !$0 { library.errorMessage = nil } })) {
            Button("OK") { library.errorMessage = nil }
        } message: { Text(library.errorMessage ?? "") }
    }

    private func open(_ url: URL) {
        if library.opening { pendingURL = url; return }
        pendingURL = nil
        Task { await library.open(url, accounts: bootstrap.accounts) }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(library.sections) { section in
                    Section(accounts.account(section.id)?.label ?? "Local") {
                        ForEach(section.lists) { list in
                            let url = section.store.documentURL(for: list.id)
                            if library.document?.fileURL == url {
                                Label(library.title, systemImage: "checkmark")
                            } else {
                                Button(list.name) { open(url) }
                            }
                        }
                        if library.sections.count > 1 {
                            Button("New List", systemImage: "doc.badge.plus") {
                                Task { await library.create(accounts: bootstrap.accounts, store: section.store) }
                            }
                        }
                    }
                }
                Divider()
                Button("New List", systemImage: "doc.badge.plus") {
                    Task { await library.create(accounts: bootstrap.accounts) }
                }.keyboardShortcut("n")
                Button("Open…", systemImage: "folder") { importing = true }.keyboardShortcut("o")
            } label: {
                HStack(spacing: 6) {
                    Text(library.title).font(.headline).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .frame(minHeight: 44)
            }
            .accessibilityLabel("Current todo list, \(library.title)")
            .disabled(library.opening)
            Spacer(minLength: 4)
            if canCreate && !library.opening {
                Button("Create Issue", action: editor.createIssue).font(.subheadline.weight(.medium))
            } else {
                Text(progress).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            Button(action: editor.addTask) {
                Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Add Task")
            .disabled(library.document == nil || library.opening)
            moreMenu
        }
        .lineLimit(1)
        .padding(.leading, 20).padding(.trailing, 10).padding(.vertical, 4)
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button("Toggle Task", systemImage: "checklist", action: editor.toggleTask)
                Button("Find…", systemImage: "magnifyingglass") {
                    editor.findInteraction?.presentFindNavigator(showingReplace: false)
                }.keyboardShortcut("f")
                Button("Save", systemImage: "square.and.arrow.down", action: library.save).keyboardShortcut("s")
                Button("Save a Copy…", systemImage: "square.and.arrow.up") { exporting = true }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            }.disabled(library.document == nil || library.opening)
            if !accounts.all.isEmpty {
                Menu("Default for This List", systemImage: "person.crop.circle") {
                    ForEach(accounts.all, id: \.id) { account in
                        Button {
                            library.setDefault(account.id)
                        } label: {
                            if account.id == library.defaultID { Label(account.label, systemImage: "checkmark") }
                            else { Text(account.label) }
                        }
                    }
                }
            }
            Section("YouTrack") {
                if accounts.all.count > 1 {
                    Menu("Active Account") {
                        ForEach(accounts.all, id: \.id) { account in
                            Button { bootstrap.activate(account.id) } label: {
                                if account.id == bootstrap.storedAccount?.id { Label(account.label, systemImage: "checkmark") }
                                else { Text(account.label) }
                            }
                        }
                    }
                }
                if bootstrap.isSignedIn {
                    Button("Issues", systemImage: "tray") { sheet = .issues }
                    Button("Boards", systemImage: "rectangle.3.group") { sheet = .boards }
                    Button("New Issue", systemImage: "square.and.pencil") { sheet = .newIssue }
                }
                Button("Add Account…", systemImage: "person.badge.plus") { sheet = .account }
                Button("Reload Accounts", systemImage: "arrow.clockwise", action: bootstrap.reloadAccounts)
                if bootstrap.isSignedIn {
                    Button("Sign Out of \(bootstrap.accountName ?? "YouTrack")", role: .destructive) {
                        Task {
                            await bootstrap.signOut()
                            library.errorMessage = bootstrap.errorMessage
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
        }
        .accessibilityLabel("List Actions")
    }
}

private struct YouTrekMobileSetupView: View {
    @ObservedObject var bootstrap: YouTrekMobileBootstrap
    @Environment(\.dismiss) private var dismiss
    @State private var baseURLString = ""
    @State private var token = ""
    @State private var alias = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://work.youtrack.cloud", text: $baseURLString)
                        .keyboardType(.URL).accessibilityLabel("YouTrack server URL")
                    SecureField("Permanent token", text: $token)
                    TextField("Short name (optional)", text: $alias)
                } footer: {
                    Text("Use a short name like work to link issues with work:YT-42. Use letters, numbers, underscores or hyphens.")
                }
                if let tokenPortalURL { Link("Get a permanent token", destination: tokenPortalURL) }
                if bootstrap.canSignIn {
                    Button("Sign In with Browser") { Task { await bootstrap.signIn(); finish() } }
                }
                if let error = bootstrap.errorMessage { Text(error).foregroundStyle(.red) }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .disabled(bootstrap.isAuthenticating)
            .navigationTitle("Add Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(bootstrap.isAuthenticating) }
                ToolbarItem(placement: .confirmationAction) {
                    if bootstrap.isAuthenticating { ProgressView() }
                    else {
                        Button("Connect") {
                            Task {
                                await bootstrap.connect(server: baseURLString, token: token, alias: alias)
                                finish()
                            }
                        }.disabled(!canSubmitToken)
                    }
                }
            }
        }
        .interactiveDismissDisabled(bootstrap.isAuthenticating)
        .onAppear { bootstrap.errorMessage = nil }
    }

    private func finish() {
        if bootstrap.errorMessage == nil { dismiss() }
    }

    private var canSubmitToken: Bool {
        !baseURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var tokenPortalURL: URL? {
        let trimmedURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let apiURL = URL(string: trimmedURL), ["http", "https"].contains(apiURL.scheme?.lowercased() ?? ""),
              apiURL.host != nil, apiURL.user == nil, apiURL.password == nil else {
            return nil
        }

        var uiBase = apiURL
        if uiBase.lastPathComponent.lowercased() == "api" {
            uiBase.deleteLastPathComponent()
        }
        if let host = uiBase.host?.lowercased(), host.hasSuffix(".youtrack.cloud") {
            if var components = URLComponents(url: uiBase, resolvingAgainstBaseURL: false) {
                components.path = ""
                if let cleaned = components.url {
                    uiBase = cleaned
                }
            }
        }

        uiBase.appendPathComponent("users")
        uiBase.appendPathComponent("me")
        var components = URLComponents(url: uiBase, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "tab", value: "account-security")]
        return components?.url
    }
}

private struct MobileIssuesTabView: View {
    @ObservedObject var bootstrap: YouTrekMobileBootstrap

    var body: some View {
        NavigationStack {
            Group {
                if bootstrap.issues.isEmpty {
                    ContentUnavailableView(
                        bootstrap.isSyncing || bootstrap.isLoadingCache ? "Loading Issues" : "No Issues",
                        systemImage: bootstrap.isSyncing || bootstrap.isLoadingCache ? "arrow.triangle.2.circlepath" : "tray",
                        description: Text(bootstrap.isSyncing || bootstrap.isLoadingCache ? "Pull to refresh or wait for the initial sync to finish." : "Your default unresolved issue list is empty.")
                    )
                } else {
                    List(bootstrap.issues) { issue in
                        MobileIssueRow(issue: issue)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Issues")
            .toolbar {
                MobileWorkspaceToolbar(bootstrap: bootstrap)
            }
            .refreshable {
                await bootstrap.refresh()
            }
            .safeAreaInset(edge: .top) {
                MobileWorkspaceStatusView(bootstrap: bootstrap)
            }
        }
    }
}

private struct MobileBoardsTabView: View {
    @ObservedObject var bootstrap: YouTrekMobileBootstrap

    var body: some View {
        NavigationStack {
            Group {
                if bootstrap.boards.isEmpty {
                    ContentUnavailableView(
                        "No Favorite Boards",
                        systemImage: "rectangle.3.group",
                        description: Text("Mark a board as a favorite in YouTrack to see it here.")
                    )
                } else {
                    List(bootstrap.boards) { board in
                        NavigationLink(value: board) {
                            MobileBoardRow(board: board)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Boards")
            .navigationDestination(for: IssueBoard.self) { board in
                MobileBoardIssuesView(bootstrap: bootstrap, board: board)
            }
            .toolbar {
                MobileWorkspaceToolbar(bootstrap: bootstrap)
            }
            .refreshable {
                await bootstrap.refresh()
            }
            .safeAreaInset(edge: .top) {
                MobileWorkspaceStatusView(bootstrap: bootstrap)
            }
        }
    }
}

private struct MobileBoardIssuesView: View {
    @ObservedObject var bootstrap: YouTrekMobileBootstrap
    let board: IssueBoard

    @State private var issues: [IssueSummary] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if issues.isEmpty {
                ContentUnavailableView(
                    isLoading ? "Loading Board" : "No Issues",
                    systemImage: isLoading ? "arrow.triangle.2.circlepath" : "rectangle.3.group",
                    description: Text(isLoading ? "Fetching issues for this board." : "This board does not currently expose any issues in the default sprint scope.")
                )
            } else {
                List(issues) { issue in
                    MobileIssueRow(issue: issue)
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(board.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await reload()
        }
        .refreshable {
            await reload()
        }
        .safeAreaInset(edge: .top) {
            if let errorMessage {
                MobileInlineMessage(text: errorMessage, tone: .error)
            }
        }
    }

    private func reload() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            issues = try await bootstrap.fetchBoardIssues(for: board)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct MobileNewIssueTabView: View {
    @ObservedObject var bootstrap: YouTrekMobileBootstrap

    @State private var title: String = ""
    @State private var description: String = ""
    @State private var selectedProjectIdentifier: String = ""
    @State private var errorMessage: String?
    @State private var successMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if let successMessage {
                    Section {
                        MobileInlineMessage(text: successMessage, tone: .success)
                    }
                    .listRowBackground(Color.clear)
                }

                if let errorMessage {
                    Section {
                        MobileInlineMessage(text: errorMessage, tone: .error)
                    }
                    .listRowBackground(Color.clear)
                }

                Section("Project") {
                    if bootstrap.isLoadingProjects {
                        ProgressView("Loading projects...")
                    } else if bootstrap.projects.isEmpty {
                        Text("No projects available for issue creation.")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Project", selection: $selectedProjectIdentifier) {
                            ForEach(bootstrap.projects) { project in
                                Text(project.displayName)
                                    .tag(projectIdentifier(for: project))
                            }
                        }
                    }
                }

                Section("Details") {
                    TextField("Issue title", text: $title, axis: .vertical)
                        .lineLimit(2...4)

                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(6...12)
                }

                Section {
                    Button {
                        Task {
                            await createIssue()
                        }
                    } label: {
                        if bootstrap.isSubmittingIssue {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                        } else {
                            Text("Create Issue")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(!canCreateIssue)
                }
            }
            .navigationTitle("New Issue")
            .toolbar {
                MobileWorkspaceToolbar(bootstrap: bootstrap)
            }
            .task {
                await loadProjects()
            }
            .safeAreaInset(edge: .top) {
                MobileWorkspaceStatusView(bootstrap: bootstrap)
            }
        }
    }

    private var canCreateIssue: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !selectedProjectIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !bootstrap.isSubmittingIssue
    }

    private func loadProjects() async {
        do {
            try await bootstrap.loadProjectsIfNeeded()
            if selectedProjectIdentifier.isEmpty, let first = bootstrap.projects.first {
                selectedProjectIdentifier = projectIdentifier(for: first)
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createIssue() async {
        do {
            let issue = try await bootstrap.createIssue(
                title: title,
                description: description,
                projectIdentifier: selectedProjectIdentifier
            )
            title = ""
            description = ""
            successMessage = "Created \(issue.readableID)"
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func projectIdentifier(for project: IssueProject) -> String {
        let shortName = project.shortName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return shortName.isEmpty ? project.id : shortName
    }
}

private struct MobileIssueRow: View {
    let issue: IssueSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(issue.readableID)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(issue.updatedAt, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Text(issue.title)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)

            HStack(spacing: 8) {
                Text(issue.projectName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(issue.status.displayName)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(issue.status.isClosed ? .secondary : .primary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct MobileBoardRow: View {
    let board: IssueBoard

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(board.name)
                .font(.body.weight(.medium))

            if let sprintName = board.sprintName(for: board.defaultSprintFilter) {
                Text(sprintName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if !board.projectNames.isEmpty {
                Text(board.projectNames.joined(separator: ", "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                Text("Favorite board")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct MobileWorkspaceToolbar: ToolbarContent {
    @ObservedObject var bootstrap: YouTrekMobileBootstrap
    @Environment(\.dismiss) private var dismiss

    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Done") { dismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                Task { await bootstrap.refresh() }
            } label: {
                if bootstrap.isSyncing { ProgressView() }
                else { Label("Refresh", systemImage: "arrow.clockwise") }
            }
            .disabled(bootstrap.isSyncing || bootstrap.isLoadingCache)
        }
    }
}

private struct MobileWorkspaceStatusView: View {
    @ObservedObject var bootstrap: YouTrekMobileBootstrap

    var body: some View {
        if let errorMessage = bootstrap.errorMessage {
            MobileInlineMessage(text: errorMessage, tone: .error)
                .padding(.top, 4)
        } else if let lastRefreshAt = bootstrap.lastRefreshAt, !bootstrap.isSyncing {
            MobileInlineMessage(
                text: "Last refresh \(lastRefreshAt.formatted(date: .abbreviated, time: .shortened))",
                tone: .info
            )
            .padding(.top, 4)
        }
    }
}

private struct MobileInlineMessage: View {
    enum Tone {
        case info
        case success
        case error

        var fill: Color {
            switch self {
            case .info:
                return Color.blue.opacity(0.12)
            case .success:
                return Color.green.opacity(0.14)
            case .error:
                return Color.red.opacity(0.16)
            }
        }

        var stroke: Color {
            switch self {
            case .info:
                return Color.blue.opacity(0.28)
            case .success:
                return Color.green.opacity(0.3)
            case .error:
                return Color.red.opacity(0.32)
            }
        }

        var foreground: Color {
            switch self {
            case .info:
                return .blue
            case .success:
                return .green
            case .error:
                return .red
            }
        }
    }

    let text: String
    let tone: Tone

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(tone.foreground)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tone.fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(tone.stroke, lineWidth: 1)
            )
            .padding(.horizontal, 16)
    }
}
