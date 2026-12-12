import SwiftUI

struct IdeaListDetailView: View {
    let onUpdate: (IdeaList) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editableList: IdeaList
    @State private var lastSavedList: IdeaList
    @State private var showingShareSheet = false
    @State private var isEditing = false
    @State private var listUnavailable = false
    @State private var hasImportedChanges = false
    @State private var confirmOverwrite = false
    @State private var editMode: EditMode = .inactive
    @State private var ideaIdentifiers: [UUID] = []
    @State private var starredKeys: Set<String> = PersistenceManager.shared.loadStarredIdeaKeys()

    init(ideaList: IdeaList, onUpdate: @escaping (IdeaList) -> Void = { _ in }) {
        self.onUpdate = onUpdate
        _editableList = State(initialValue: ideaList)
        _lastSavedList = State(initialValue: ideaList)
        _ideaIdentifiers = State(initialValue: ideaList.ideas.map { _ in UUID() })
    }

    var body: some View {
        NavigationStack {
            Group {
                if isEditing {
                    editingContent
                } else {
                    readOnlyContent
                }
            }
            .navigationTitle("Idea List Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if isEditing {
                        Button("Cancel") {
                            cancelEditing()
                        }
                    } else {
                        Button("Done") {
                            dismiss()
                        }
                    }
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if isEditing {
                        Button("Save") {
                            if hasImportedChanges {
                                confirmOverwrite = true
                            } else {
                                saveChanges()
                            }
                        }
                        .disabled(!hasChanges)
                    } else {
                        Button {
                            showingShareSheet = true
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }

                        Button {
                            startEditing()
                        } label: {
                            Image(systemName: "pencil")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showingShareSheet) {
            if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
               let _ = windowScene.windows.first?.rootViewController {
                ShareSheet(activityItems: [editableList.formattedForExport])
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .onReceive(NotificationCenter.default.publisher(for: .externalIdeasImported)) { event in
            starredKeys = PersistenceManager.shared.loadStarredIdeaKeys()
            guard let updated = PersistenceManager.shared.loadList(id: editableList.id), updated.isComplete else {
                if let affected = event.object as? Set<UUID>, affected.contains(editableList.id) {
                    if hasChanges { listUnavailable = true } else { dismiss() }
                }
                return
            }
            guard updated.ideas != lastSavedList.ideas else { return }
            let preserveEdits = isEditing && hasChanges && editableList.ideas != updated.ideas
            lastSavedList = updated
            hasImportedChanges = preserveEdits
            if !preserveEdits {
                editableList = updated
                ideaIdentifiers = updated.ideas.map { _ in UUID() }
            }
        }
        .alert("This list was removed", isPresented: $listUnavailable) {
            Button("Save Edits as Draft") {
                let draft = IdeaList(prompt: editableList.prompt, ideas: editableList.ideas)
                if PersistenceManager.shared.saveDraft(draft) { dismiss() }
            }
            Button("Discard Edits", role: .destructive) { dismiss() }
        } message: {
            Text("You can keep your edits as a new draft without restoring the original list.")
        }
        .alert("Replace synced changes?", isPresented: $confirmOverwrite) {
            Button("Keep Editing", role: .cancel) {}
            Button("Use Synced Version") { cancelEditing() }
            Button("Replace with My Edits", role: .destructive) { saveChanges() }
        } message: {
            Text("This list changed during sync while you were editing. Saving your edits will replace the imported version.")
        }
        .onChange(of: isEditing) { _, editing in
            withAnimation {
                editMode = editing ? .active : .inactive
            }
        }
    }

    private var readOnlyContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection

                Divider()

                ideasDisplaySection
            }
            .padding()
        }
    }

    private var editingContent: some View {
        List {
            Section {
                headerSection
            }

            Section(header: Text("Ideas")) {
                ForEach(Array(zip(ideaIdentifiers.indices, ideaIdentifiers)), id: \.1) { index, _ in
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(index + 1).")
                            .font(.body)
                            .foregroundColor(.secondary)
                            .frame(width: 28, alignment: .trailing)

                        TextField("Idea \(index + 1)", text: bindingForIdea(at: index), axis: .vertical)
                            .lineLimit(1...4)
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(.vertical, 4)
                }
                .onMove(perform: moveIdeas)
                .onDelete(perform: deleteIdeas)

                Button(action: addNewIdea) {
                    HStack {
                        Image(systemName: "plus.circle.fill")
                            .foregroundColor(.accentColor)
                        Text("Add Idea")
                            .foregroundColor(.accentColor)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, $editMode)
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: editableList.prompt.flexibleCategory.icon)
                    .foregroundColor(editableList.prompt.flexibleCategory.colorValue)
                    .font(.title)

                Text(editableList.prompt.formattedTitle)
                    .font(.title2)
                    .fontWeight(.bold)
            }

            Label(editableList.prompt.flexibleCategory.name, systemImage: "tag.fill")
                .font(.caption)
                .foregroundColor(.secondary)

            Label(
                editableList.createdDate.formatted(date: .long, time: .shortened),
                systemImage: "calendar"
            )
            .font(.caption)
            .foregroundColor(.secondary)
        }
    }

    private var ideasDisplaySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ideas")
                .font(.headline)

            ForEach(Array(editableList.ideas.enumerated()), id: \.offset) { index, idea in
                let trimmed = idea.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let key = starKey(for: trimmed)
                    let isStarred = starredKeys.contains(key)
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).")
                            .font(.body)
                            .fontWeight(.medium)
                            .foregroundColor(.secondary)
                            .frame(width: 30, alignment: .trailing)

                        Text(trimmed)
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer()

                        Button {
                            toggleStar(key: key)
                        } label: {
                            Image(systemName: isStarred ? "star.fill" : "star")
                                .font(.body)
                                .foregroundColor(isStarred ? .yellow : .secondary.opacity(0.4))
                        }
                        .buttonStyle(PlainButtonStyle())
                        .accessibilityLabel(isStarred ? "Remove from Best Ideas" : "Add to Best Ideas")

                        ShareLink(item: trimmed) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption)
                                .foregroundColor(.secondary.opacity(0.5))
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var hasChanges: Bool {
        editableList.ideas != lastSavedList.ideas
    }

    private func bindingForIdea(at index: Int) -> Binding<String> {
        Binding(
            get: {
                guard editableList.ideas.indices.contains(index) else { return "" }
                return editableList.ideas[index]
            },
            set: { newValue in
                guard editableList.ideas.indices.contains(index) else { return }
                editableList.ideas[index] = newValue
            }
        )
    }

    private func moveIdeas(from offsets: IndexSet, to destination: Int) {
        editableList.ideas.move(fromOffsets: offsets, toOffset: destination)
        ideaIdentifiers.move(fromOffsets: offsets, toOffset: destination)
    }

    private func deleteIdeas(at offsets: IndexSet) {
        editableList.ideas.remove(atOffsets: offsets)
        ideaIdentifiers.remove(atOffsets: offsets)
    }

    private func addNewIdea() {
        editableList.ideas.append("")
        ideaIdentifiers.append(UUID())
    }

    private func startEditing() {
        lastSavedList = editableList
        ideaIdentifiers = editableList.ideas.map { _ in UUID() }
        isEditing = true
    }

    private func cancelEditing() {
        hasImportedChanges = false
        editableList = lastSavedList
        ideaIdentifiers = editableList.ideas.map { _ in UUID() }
        isEditing = false
    }

    private func saveChanges() {
        guard PersistenceManager.shared.loadList(id: editableList.id)?.isComplete == true else {
            listUnavailable = true
            return
        }
        var updatedList = editableList
        updatedList.ideas = updatedList.ideas.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        updatedList.modifiedDate = Date()
        updatedList.isComplete = true

        guard PersistenceManager.shared.saveCompleted(updatedList) else { return }
        hasImportedChanges = false
        editableList = updatedList
        lastSavedList = updatedList
        onUpdate(updatedList)

        isEditing = false
    }

    private func starKey(for ideaText: String) -> String {
        "\(editableList.id.uuidString):\(ideaText)"
    }

    private func toggleStar(key: String) {
        if starredKeys.contains(key) {
            starredKeys.remove(key)
        } else {
            starredKeys.insert(key)
        }
        PersistenceManager.shared.saveStarredIdeaKeys(starredKeys)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
