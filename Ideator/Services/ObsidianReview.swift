import Foundation

/// Persist only the pending decision and version fingerprints. Previews are
/// read again under file coordination when the user opens a review.
struct ObsidianReview {
    enum Issue: String, Codable {
        case divergent, malformed, metadata, unavailable, matching
    }

    enum Choice: String, Codable, CaseIterable {
        case local, vault, both
    }

    struct Pending: Codable, Equatable {
        let token: UUID
        var issue: Issue
        // Losing access during a review must never grant permission to
        // overwrite either version when access returns.
        var requiresConfirmation: Bool
        var choice: Choice?
        var versions: Data?

        init(issue: Issue) {
            self.token = UUID()
            self.issue = issue
            requiresConfirmation = issue == .divergent
        }
    }

    struct Summary: Identifiable {
        let id: UUID
        let title: String
        let issue: Issue
        let lastSynced: Date?
    }

    struct Preview {
        let ideas: [String]
        let revision: VaultMirror.Revision
        let versions: Data
    }

    enum Resolution {
        case resolved, changed, unavailable
    }

    let token: UUID
    let local: IdeaList
    let issue: Issue
    let preview: Preview?
    let choice: Choice?
}
