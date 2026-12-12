import Foundation

/// Only user-authored content belongs in the private library. StoreKit,
/// folder bookmarks, notifications and other device settings stay local.
struct LibrarySnapshot {
    var drafts: [IdeaList] = []
    var completed: [IdeaList] = []
    var customPrompts: [Prompt] = []
    var favoritePromptIds: Set<UUID> = []
    var starredIdeaKeys: Set<String> = []
}
