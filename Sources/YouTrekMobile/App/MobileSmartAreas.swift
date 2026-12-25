import SwiftUI
import UniformTypeIdentifiers

struct MobileSmartAreas: View {
    private struct Area: Identifiable, Codable, Equatable {
        var id = UUID()
        var account: UUID?
        var queries: [UUID: String] = [:]
        var expanded = false
    }

    let accounts: TodoAccounts
    let key: String
    let limit: CGFloat
    let insert: (String) -> Void
    let addAccount: () -> Void
    @State private var areas: [Area]
    @State private var removing: UUID?

    init(accounts: TodoAccounts, key: String, limit: CGFloat, insert: @escaping (String) -> Void, addAccount: @escaping () -> Void) {
        self.accounts = accounts
        self.limit = limit
        self.insert = insert
        self.key = "YouTrek.SmartAreas." + key
        self.addAccount = addAccount
        let saved = UserDefaults.standard.data(forKey: self.key).flatMap { try? JSONDecoder().decode([Area].self, from: $0) }
        _areas = State(initialValue: saved ?? [Area(account: accounts.defaultID)])
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach($areas) { $area in
                        areaView($area, reader: reader)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(.bar)
        .onChange(of: accounts.all.map(\.id), initial: true) { _, _ in
            for index in areas.indices where areas[index].account == nil {
                areas[index].account = accounts.defaultID ?? accounts.all.first?.id
            }
        }
        .onChange(of: areas, initial: true) { _, value in
            if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
        }
        .confirmationDialog("Remove this Smart Area?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible) {
            Button("Remove Saved Searches", role: .destructive) { areas.removeAll { $0.id == removing } }
        }
        .frame(height: min(limit, areas.reduce(CGFloat.zero) { total, area in
            total + 46 + (area.expanded ? (accounts.account(area.account) == nil ? 52 : 202) : 0)
        }))
    }

    private func areaView(_ binding: Binding<Area>, reader: ScrollViewProxy) -> some View {
        @Binding var area: Area
        _area = binding
        return VStack(spacing: 0) {
            Divider()
            HStack {
                Button {
                    area.expanded.toggle()
                } label: {
                    HStack {
                        Image(systemName: area.expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.bold())
                        Text("Smart Area").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.primary)
                    .frame(minHeight: 44)
                }
                .accessibilityValue(area.expanded ? "Expanded" : "Collapsed")
                Spacer()
                if !accounts.all.isEmpty {
                    Menu {
                        ForEach(accounts.all, id: \.id) { account in
                            Button(account.label) { area.account = account.id }
                        }
                    } label: {
                        Text(accounts.account(area.account)?.alias ?? "Account").lineLimit(1)
                    }
                    .accessibilityLabel("Smart Area account")
                    if areas.count > 1 {
                        Button("Remove Smart Area", systemImage: "minus") { removing = area.id }
                            .labelStyle(.iconOnly).frame(width: 36, height: 44)
                    }
                    Button("Add Smart Area", systemImage: "plus") {
                        let next = Area(account: area.account, expanded: true)
                        areas.append(next)
                        DispatchQueue.main.async { reader.scrollTo(next.id, anchor: .bottom) }
                    }
                    .labelStyle(.iconOnly).frame(width: 36, height: 44)
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 18)
            if area.expanded {
                if let account = accounts.account(area.account) {
                    SmartSearch(account: account, qualify: accounts.all.count > 1 || account.id != accounts.defaultID, insert: insert,
                                query: Binding(get: { area.queries[account.id] ?? "" },
                                               set: { area.queries[account.id] = $0 }))
                        .id(account.id)
                        .frame(height: 202)
                } else {
                    Button("Connect a YouTrack Account", action: addAccount).frame(height: 52)
                }
            }
        }
        .id(area.id)
    }
}

private struct SmartSearch: View {
    let account: TodoAccount
    let qualify: Bool
    let insert: (String) -> Void
    @Binding var query: String
    @Environment(\.scenePhase) private var phase
    @State private var draft = ""
    @State private var reload = UUID()
    @State private var results: [IssuePreview] = []
    @State private var selected = Set<String>()
    @State private var error: String?
    @State private var loading = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                TextField("project: ABC #Unresolved", text: $draft)
                    .accessibilityLabel("YouTrack query")
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .submitLabel(.search)
                    .onSubmit(run)
                Button("Refresh Issues", systemImage: "arrow.clockwise", action: run)
                    .labelStyle(.iconOnly).frame(width: 36, height: 38)
            }
            HStack {
                if loading { ProgressView().controlSize(.small) }
                if let error { Text(error).foregroundStyle(.red).lineLimit(2) }
                else if query.isEmpty { Text("Search YouTrack to add issues to your list.") }
                else if !loading { Text("\(results.count) issues") }
                Spacer()
                if !selected.isEmpty {
                    Button("Copy IDs", action: copyIDs).keyboardShortcut("c")
                    Button("Add Tasks (\(selected.count))") {
                        insert(qualifiedIDs)
                        selected.removeAll()
                    }
                    .buttonStyle(.bordered)
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(results, id: \.readableID) { issue in
                        Button {
                            if !selected.insert(issue.readableID).inserted { selected.remove(issue.readableID) }
                        } label: {
                            HStack {
                                Image(systemName: selected.contains(issue.readableID) ? "checkmark.circle.fill" : "circle")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(issue.readableID + "  ·  " + issue.status).font(.caption).foregroundStyle(.secondary)
                                    Text(issue.title).font(.subheadline).lineLimit(2).foregroundStyle(.primary)
                                }
                                Spacer()
                            }
                            .multilineTextAlignment(.leading).padding(.vertical, 5).contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(selected.contains(issue.readableID) ? .isSelected : [])
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .onAppear { draft = query }
        .task(id: phase == .active ? reload : nil) {
            guard phase == .active, !query.isEmpty, let search = account.lookup.search else { return }
            while !Task.isCancelled {
                loading = true
                do {
                    let fetched = try await search(query)
                    guard !Task.isCancelled else { return }
                    results = fetched
                    selected.formIntersection(fetched.map(\.readableID))
                    error = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = error.localizedDescription
                }
                loading = false
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    private func run() {
        focused = false
        let submitted = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if submitted != query {
            results = []
            selected = []
            error = nil
            loading = false
            query = submitted
        }
        reload = UUID()
    }

    private var selectedIDs: [String] {
        results.map(\.readableID).filter(selected.contains)
    }

    private var qualifiedIDs: String {
        selectedIDs.map { qualify ? account.alias + ":" + $0 : $0 }.joined(separator: "\n")
    }

    private func copyIDs() {
        UIPasteboard.general.setItems([[
            UTType.utf8PlainText.identifier: selectedIDs.joined(separator: "\n"),
            MobileTodoTextView.issueIDsType: Data(qualifiedIDs.utf8)
        ]])
    }
}
