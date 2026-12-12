import SwiftUI

struct ObsidianConflictSection: View {
    @AppStorage(ObsidianSyncManager.reviewsKey, store: .app) private var pending: Data?

    var body: some View {
        if pending != nil {
            NavigationLink {
                ObsidianReviewList()
            } label: {
                Label("Review Sync Issues", systemImage: "exclamationmark.triangle")
            }
            .accessibilityIdentifier("obsidian.review")
        }
    }
}

private extension ObsidianReview.Issue {
    var description: String {
        switch self {
        case .divergent: return "Both versions changed"
        case .matching: return "The ideas match. Retry sync to update the last sync date."
        case .malformed: return "The note needs a numbered list. Repair the Markdown in your vault and retry."
        case .metadata: return "The note’s heading or metadata changed. Restore the original heading and metadata in your vault and retry."
        case .unavailable: return "The note is unavailable. Check that the vault is connected and the file is downloaded, then retry."
        }
    }
}

private extension ObsidianReview.Choice {
    var title: String {
        switch self {
        case .local: return "Keep Local"
        case .vault: return "Keep Vault"
        case .both: return "Save Both"
        }
    }

    var explanation: String {
        switch self {
        case .local: return "Replace the vault note with the version on this device."
        case .vault: return "Replace the ideas on this device with the ideas in the vault."
        case .both: return "Save the ideas on this device as a new draft and use the vault ideas in the original list."
        }
    }
}

private struct ObsidianReviewList: View {
    @AppStorage(ObsidianSyncManager.reviewsKey, store: .app) private var pending: Data?
    @State private var summaries: [ObsidianReview.Summary] = []

    var body: some View {
        List(summaries) { summary in
            NavigationLink {
                ObsidianReviewDetail(summary: summary)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: summary.title).font(.headline)
                    Text(summary.issue.description)
                    LastSyncDate(date: summary.lastSynced)
                }
            }
        }
        .navigationTitle("Review Sync Issues")
        .task(id: pending) { summaries = await ObsidianSyncManager.shared.reviewSummaries() }
    }
}

private struct LastSyncDate: View {
    let date: Date?
    var body: some View {
        Text(date.map { "Last synced \($0.formatted())" } ?? "No recorded sync date").font(.footnote).foregroundStyle(.secondary)
    }
}

private struct ObsidianReviewDetail: View {
    let summary: ObsidianReview.Summary
    private let manager = ObsidianSyncManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var review: ObsidianReview?
    @State private var choice: ObsidianReview.Choice?
    @State private var confirming = false
    @State private var notice: String?
    @State private var busy = true

    var body: some View {
        Form {
            Section {
                Text(verbatim: summary.title).font(.headline)
                LastSyncDate(date: summary.lastSynced)
                if let notice { Text(notice).foregroundStyle(.orange) }
                if busy { ProgressView() }
            }
            if let review {
                ideasSection("On this device", ideas: review.local.ideas)
                if let preview = review.preview, preview.ideas != review.local.ideas {
                    ideasSection("In the vault", ideas: preview.ideas)
                    actions(review)
                } else {
                    Section {
                        Text(review.issue.description)
                        Button("Retry Sync") {
                            busy = true
                            Task {
                                await manager.retryReview(id: summary.id)
                                await refresh()
                            }
                        }
                    }
                }
            }
        }
        .disabled(busy)
        .navigationTitle("Review Note")
        .task { await refresh() }
    }

    private func ideasSection(_ title: String, ideas: [String]) -> some View {
        Section(title) {
            if ideas.isEmpty { Text("No ideas").foregroundStyle(.secondary) }
            ForEach(ideas.indices, id: \.self) { index in
                Text(verbatim: "\(index + 1). \(ideas[index])")
            }
        }
    }

    private func actions(_ review: ObsidianReview) -> some View {
        Section("Choose a version") {
            ForEach(ObsidianReview.Choice.allCases, id: \.self) { option in
                Button {
                    choice = option
                    manager.select(option, for: review)
                } label: {
                    HStack {
                        Text(option.title)
                        Spacer()
                        if option == choice { Image(systemName: "checkmark") }
                    }
                }
                .accessibilityAddTraits(option == choice ? .isSelected : [])
            }
            if let choice {
                Text(choice.explanation)
                Button("Apply Choice") { confirming = true }
                    .alert("\(choice.title)?", isPresented: $confirming) {
                        Button("Cancel", role: .cancel) {}
                        Button(choice.title, role: choice == .both ? nil : .destructive) {
                            busy = true
                            Task {
                                switch await manager.resolve(review, keeping: choice) {
                                case .resolved: dismiss()
                                case .changed: await refresh("A version changed. Review the latest ideas before choosing again.")
                                case .unavailable: await refresh("Couldn’t apply your choice. Check vault access and try again.")
                                }
                            }
                        }
                    } message: { Text(choice.explanation) }
            }
        }
    }

    private func refresh(_ message: String? = nil) async {
        guard let refreshed = await manager.review(id: summary.id) else {
            dismiss()
            return
        }
        review = refreshed
        choice = refreshed.choice
        notice = message
        busy = false
    }
}
