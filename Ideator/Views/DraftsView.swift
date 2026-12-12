import SwiftUI

struct DraftsView: View {
    let ideaListViewModel: IdeaListViewModel
    let promptViewModel: PromptViewModel
    @Binding var isEditingDraft: Bool
    @State private var refreshID = 0
    @State private var loaded = false
    @State private var drafts: [IdeaList] = []
    @State private var selectedDraft: IdeaList?
    
    var body: some View {
        NavigationStack {
            Group {
                if !loaded {
                    ProgressView("Loading Drafts…")
                } else if drafts.isEmpty {
                    emptyStateView
                } else {
                    draftsList
                }
            }
            .navigationTitle("Drafts")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: refreshID) {
                let result = await Task.detached(priority: .userInitiated) {
                    PersistenceManager.shared.loadDrafts().sorted { $0.modifiedDate > $1.modifiedDate }
                }.value
                guard !Task.isCancelled else { return }
                drafts = result
                loaded = true
            }
            // Vault edits are imported in the background, so refresh when they land
            .onReceive(NotificationCenter.default.publisher(for: .externalIdeasImported)) { _ in
                loadDrafts()
            }
            .sheet(item: $selectedDraft, onDismiss: {
                isEditingDraft = false
                loadDrafts()
            }) { _ in
                IdeaInputView(viewModel: ideaListViewModel, promptViewModel: promptViewModel)
            }
        }
    }
    
    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text")
                .font(.system(size: 80))
                .foregroundColor(.gray)
                .accessibilityHidden(true)
            
            Text("No Drafts Yet")
                .accessibilityIdentifier("drafts.empty")
                .font(.title2)
                .fontWeight(.bold)
            
            Text("Your unfinished idea lists will appear here")
                .font(.body)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
    
    private var draftsList: some View {
        List {
            ForEach(drafts) { draft in
                DraftRow(draft: draft) {
                    ideaListViewModel.resumeDraft(draft)
                    isEditingDraft = true
                    selectedDraft = draft
                }
            }
            .onDelete(perform: deleteDrafts)
        }
        .listStyle(PlainListStyle())
    }
    
    private func loadDrafts() {
        refreshID += 1
    }

    private func deleteDrafts(at offsets: IndexSet) {
        for index in offsets {
            PersistenceManager.shared.deleteDraft(withId: drafts[index].id)
        }
        loadDrafts()
    }
}

struct DraftRow: View {
    let draft: IdeaList
    let onTap: () -> Void
    
    private var filledIdeasCount: Int {
        draft.ideas.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }
    
    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: draft.prompt.flexibleCategory.icon)
                        .foregroundColor(draft.prompt.flexibleCategory.colorValue)
                        .font(.title3)
                    
                    Text(draft.prompt.formattedTitle)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    
                    Spacer()
                }
                
                HStack {
                    ProgressView(value: draft.progress)
                        .progressViewStyle(LinearProgressViewStyle())
                        .frame(width: 80)
                    
                    Text("\(filledIdeasCount)/\(draft.prompt.suggestedCount)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    
                    Spacer()
                    
                    Text(draft.modifiedDate.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                if filledIdeasCount > 0, let firstIdea = draft.ideas.first(where: { !$0.isEmpty }) {
                    Text(firstIdea)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .padding(.top, 4)
                }
            }
            .padding(.vertical, 8)
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityIdentifier("drafts.row")
    }
}