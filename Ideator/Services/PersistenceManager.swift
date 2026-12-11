import Foundation
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "net.shadowpuppet.ideator", category: "PersistenceManager")

final class PersistenceManager {
    static let shared = PersistenceManager()
    
    private let draftsKey = "ideator_drafts"
    private let completedKey = "ideator_completed"
    private let customPromptsKey = "custom_prompts"
    private let favoritePromptIdsKey = "favorite_prompt_ids"
    private let starredIdeaKeysKey = "starred_idea_keys"

    private let defaults: UserDefaults
    private let sync: ObsidianSyncManager

    init(defaults: UserDefaults = .standard, sync: ObsidianSyncManager = .shared) {
        self.defaults = defaults
        self.sync = sync
    }
    
    func saveDraft(_ ideaList: IdeaList) {
        var drafts = loadDrafts()

        let existing = drafts.firstIndex(where: { $0.id == ideaList.id })
        if let index = existing {
            drafts[index] = ideaList
        } else {
            drafts.append(ideaList)
        }

        save(drafts, forKey: draftsKey)
        sync.syncIdeaList(ideaList)
        if existing == nil {
            NotificationCenter.default.post(name: .draftsChanged, object: nil)
        }
    }
    
    func loadDrafts() -> [IdeaList] {
        load(forKey: draftsKey) ?? []
    }
    
    func deleteDraft(withId id: UUID) {
        removeDraft(id: id, completing: false)
    }

    private func removeDraft(id: UUID, completing: Bool) {
        var drafts = loadDrafts()
        guard let removed = drafts.first(where: { $0.id == id }) else { return }
        drafts.removeAll { $0.id == id }
        save(drafts, forKey: draftsKey)

        // Only delete from Obsidian if not also saved as completed
        NotificationCenter.default.post(name: .draftsChanged, object: nil)
        if !completing, !loadCompleted().contains(where: { $0.id == id }) {
            sync.deleteFile(for: removed)
        }
    }
    
    func saveCompleted(_ ideaList: IdeaList) {
        var completed = loadCompleted()
        var saved = ideaList
        if let index = completed.firstIndex(where: { $0.id == ideaList.id }) {
            saved.completedAt = completed[index].completionDate
            completed[index] = saved
        } else {
            saved.completedAt = ideaList.completionDate
            completed.append(saved)
        }

        save(completed, forKey: completedKey)
        sync.syncIdeaList(saved)
        removeDraft(id: ideaList.id, completing: true)
        NotificationCenter.default.post(name: .completedListsChanged, object: nil)
    }
    
    func loadCompleted() -> [IdeaList] {
        load(forKey: completedKey) ?? []
    }
    
    func deleteCompleted(withId id: UUID) {
        var completed = loadCompleted()
        let removed = completed.first { $0.id == id }
        completed.removeAll { $0.id == id }
        save(completed, forKey: completedKey)

        if let removed {
            NotificationCenter.default.post(name: .completedListsChanged, object: nil)
            sync.deleteFile(for: removed)
        }
    }
    
    func getDraft(for prompt: Prompt) -> IdeaList? {
        loadDrafts().first { $0.prompt.id == prompt.id }
    }
    
    /// Merges ideas imported from the Obsidian vault. Writes storage directly
    /// instead of going through `saveDraft`/`saveCompleted` so an import doesn't
    /// bounce straight back out to the vault as a fresh write.
    @discardableResult
    func applyImportedIdeas(_ imported: [UUID: [String]], expecting: [UUID: IdeaList]? = nil) -> Set<UUID> {
        guard !imported.isEmpty else { return [] }
        var applied = Set<UUID>()

        var drafts: [IdeaList] = load(forKey: draftsKey) ?? []
        var completed: [IdeaList] = load(forKey: completedKey) ?? []

        func apply(to lists: inout [IdeaList]) -> Bool {
            var changed = false
            for index in lists.indices {
                guard let ideas = imported[lists[index].id], ideas != lists[index].ideas else { continue }
                if let expecting {
                    guard let prior = expecting[lists[index].id], prior.ideas == lists[index].ideas,
                          prior.modifiedDate == lists[index].modifiedDate else { continue }
                }
                applied.insert(lists[index].id)
                lists[index].ideas = ideas
                if lists[index].isComplete {
                    lists[index].completedAt = lists[index].completionDate
                }
                lists[index].modifiedDate = Date()
                changed = true
            }
            return changed
        }

        let draftsChanged = apply(to: &drafts)
        let completedChanged = apply(to: &completed)

        guard draftsChanged || completedChanged else { return [] }

        if draftsChanged { save(drafts, forKey: draftsKey) }
        if completedChanged { save(completed, forKey: completedKey) }
        logger.info("Imported external vault changes")
        NotificationCenter.default.post(name: .externalIdeasImported, object: nil)
        return applied
    }

    private func save<T: Codable>(_ object: T, forKey key: String) {
        do {
            let data = try JSONEncoder().encode(object)
            defaults.set(data, forKey: key)
        } catch {
            logger.error("Failed to save \(key): \(error.localizedDescription)")
        }
    }
    
    private func load<T: Codable>(forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else {
            return nil
        }
        
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            logger.error("Failed to load \(key): \(error.localizedDescription)")
            return nil
        }
    }
    
    func clearAll() {
        sync.cancelPendingWrites()
        defaults.removeObject(forKey: draftsKey)
        defaults.removeObject(forKey: completedKey)
        defaults.removeObject(forKey: customPromptsKey)
        defaults.removeObject(forKey: favoritePromptIdsKey)
        defaults.removeObject(forKey: starredIdeaKeysKey)
        NotificationCenter.default.post(name: .draftsChanged, object: nil)
        NotificationCenter.default.post(name: .completedListsChanged, object: nil)
    }

    // MARK: - Starred Ideas (Best Ideas Collection)

    func loadStarredIdeaKeys() -> Set<String> {
        load(forKey: starredIdeaKeysKey) ?? []
    }

    func saveStarredIdeaKeys(_ keys: Set<String>) {
        save(keys, forKey: starredIdeaKeysKey)
        NotificationCenter.default.post(name: .completedListsChanged, object: nil)
    }

    // MARK: - Favorite Prompts

    func loadFavoritePromptIds() -> Set<UUID> {
        load(forKey: favoritePromptIdsKey) ?? []
    }

    func saveFavoritePromptIds(_ ids: Set<UUID>) {
        save(ids, forKey: favoritePromptIdsKey)
    }
    
    // Custom Prompts Management
    func saveCustomPrompt(_ prompt: Prompt) {
        var prompts = loadCustomPrompts()
        
        // Check if prompt already exists by text
        if !prompts.contains(where: { $0.text == prompt.text }) {
            prompts.append(prompt)
            save(prompts, forKey: customPromptsKey)
        }
    }
    
    func loadCustomPrompts() -> [Prompt] {
        load(forKey: customPromptsKey) ?? []
    }
    
    func deleteCustomPrompt(withId id: UUID) {
        var prompts = loadCustomPrompts()
        prompts.removeAll { $0.id == id }
        save(prompts, forKey: customPromptsKey)
    }
}

// MARK: - Notification Names

extension Notification.Name {
    static let draftsChanged = Notification.Name("draftsChanged")
    static let completedListsChanged = Notification.Name("completedListsChanged")

    /// Posted after edits made outside the app (in the Obsidian vault) have been
    /// merged into local storage, so visible lists can reload.
    static let externalIdeasImported = Notification.Name("externalIdeasImported")
}
