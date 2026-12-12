import Foundation
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "net.shadowpuppet.ideator", category: "PersistenceManager")

final class PersistenceManager {
    static let shared = PersistenceManager()

    private let defaults: UserDefaults
    private let sync: ObsidianSyncManager
    private let store: LibraryStore

    init(defaults: UserDefaults = .app, sync: ObsidianSyncManager = .shared) {
        self.defaults = defaults
        self.sync = sync
        store = LibraryStore(defaults: defaults)
    }

    var isLibraryAvailable: Bool {
        (try? store.transaction { _ in true }) ?? false
    }

    /// The initial defaults migration still verifies all rows. Later launches
    /// need only the metadata and the two legacy one-time history migrations.
    func prepareForLaunch() throws {
        try store.transaction { rows in
            _ = try rows.metadata(.prompts) as [Prompt]?
            _ = try rows.metadata(.favorites) as Set<UUID>?
            _ = try rows.metadata(.stars) as Set<String>?
            if !defaults.bool(forKey: "PromptUsageMigrationCompleted") || !defaults.bool(forKey: "streak_migration_v1_done") {
                _ = try rows.lists(completed: true)
            }
        }
    }

    func listCount(completed: Bool) -> Int {
        perform { try store.transaction { try $0.count(completed: completed) } } ?? 0
    }

    func homeHistory(promptID: UUID?) -> (lists: [IdeaList], stars: Set<String>) {
        perform {
            try store.transaction { rows in
                let stars: Set<String> = try rows.metadata(.stars) ?? []
                return (try rows.homeLists(promptID: promptID, stars: stars), stars)
            }
        } ?? ([], [])
    }

    func librarySnapshot() throws -> LibrarySnapshot {
        try store.transaction { try $0.snapshot() }
    }

    func versionedSnapshot() throws -> (LibrarySnapshot, Int64) {
        try store.transaction { rows in
            try (rows.snapshot(), rows.revision())
        }
    }

    func cloudCheckpoint() throws -> Data? {
        try store.transaction { try $0.metadata(.checkpoint) }
    }

    func saveCloudCheckpoint(_ data: Data) throws {
        try store.transaction(write: true) { rows in
            try Task.checkCancellation()
            try rows.set(data, for: .checkpoint)
        }
    }

    private func post(_ name: Notification.Name, ids: Set<UUID>? = nil) {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: name, object: ids)
        } else {
            DispatchQueue.main.async { NotificationCenter.default.post(name: name, object: ids) }
        }
    }

    // Keep notifications and file work outside the transaction. A reader may
    // synchronously reload data in response to a notification.
    private func perform<T>(_ action: () throws -> T) -> T? {
        do { return try action() }
        catch {
            logger.error("Local library operation failed: \(String(describing: type(of: error)))")
            post(.libraryWriteFailed)
            return nil
        }
    }

    @discardableResult
    func saveDraft(_ ideaList: IdeaList) -> Bool {
        var draft = ideaList
        draft.isComplete = false
        guard let inserted = perform({
            try store.transaction(write: true) { rows in
                let previous = try rows.list(id: draft.id)
                guard previous?.isComplete != true else { throw LibraryStore.Failure.invalidData }
                try rows.put(draft, mode: .local(previous: previous))
                return previous == nil
            }
        }) else { return false }
        sync.syncIdeaList(draft)
        if inserted { post(.draftsChanged) }
        post(.libraryDidChange)
        return true
    }

    func loadDrafts() -> [IdeaList] {
        perform { try store.transaction { try $0.lists(completed: false) } } ?? []
    }

    func loadList(id: UUID) -> IdeaList? {
        perform { try store.transaction { try $0.list(id: id) } } ?? nil
    }

    func loadLists(ids: Set<UUID>? = nil) -> [IdeaList] {
        perform {
            try store.transaction { rows in
                if let ids { return try rows.lists(ids: ids) }
                return try rows.lists(completed: false) + rows.lists(completed: true)
            }
        } ?? []
    }

    func getDraft(for prompt: Prompt) -> IdeaList? {
        perform { try store.transaction { try $0.draft(promptID: prompt.id) } } ?? nil
    }

    @discardableResult
    func saveCompleted(_ ideaList: IdeaList) -> Bool {
        var saved = ideaList
        saved.isComplete = true
        guard let removedDraft = perform({
            try store.transaction(write: true) { rows in
                let previous = try rows.list(id: saved.id)
                if let previous, previous.isComplete {
                    saved.completedAt = previous.completionDate
                } else {
                    saved.completedAt = saved.completionDate
                }
                try rows.put(saved, mode: .local(previous: previous))
                return previous?.isComplete == false
            }
        }) else { return false }
        sync.syncIdeaList(saved)
        if removedDraft { post(.draftsChanged) }
        post(.completedListsChanged)
        post(.libraryDidChange)
        return true
    }

    func loadCompleted() -> [IdeaList] {
        perform { try store.transaction { try $0.lists(completed: true) } } ?? []
    }

    func deleteDraft(withId id: UUID) { delete(id, completed: false) }
    func deleteCompleted(withId id: UUID) { delete(id, completed: true) }

    private func delete(_ id: UUID, completed: Bool) {
        let removed: IdeaList? = perform {
            try store.transaction(write: true) { rows -> IdeaList? in
                guard let list = try rows.list(id: id), list.isComplete == completed else { return nil }
                try rows.delete(id: id)
                return list
            }
        } ?? nil
        guard let removed else { return }
        sync.deleteFile(for: removed)
        post(completed ? .completedListsChanged : .draftsChanged)
        post(.libraryDidChange)
    }

    /// Only accept edits to the version originally read. Saving a conflict
    /// copy and replacing the original must succeed or roll back together.
    @discardableResult
    func applyImportedIdeas(_ imported: [UUID: [String]], expecting: [UUID: IdeaList]? = nil,
                            savingCopy copy: IdeaList? = nil) -> Set<UUID> {
        guard !imported.isEmpty else { return [] }
        let applied: Set<UUID> = perform {
            try store.transaction(write: true) { rows in
                var applied = Set<UUID>()
                for var list in try rows.lists(ids: Set(imported.keys)) {
                    guard let ideas = imported[list.id], ideas != list.ideas else { continue }
                    if let expecting {
                        guard let prior = expecting[list.id], prior.ideas == list.ideas,
                              prior.modifiedDate == list.modifiedDate, prior.isComplete == list.isComplete else { continue }
                    }
                    list.ideas = ideas
                    if list.isComplete { list.completedAt = list.completionDate }
                    list.modifiedDate = Date()
                    try rows.put(list)
                    applied.insert(list.id)
                }
                if let copy, !applied.isEmpty {
                    guard !copy.isComplete, applied.count == imported.count else { throw LibraryStore.Failure.invalidData }
                    try rows.put(copy, mode: .insert)
                }
                return applied
            }
        } ?? []
        guard !applied.isEmpty else { return [] }
        if let copy {
            sync.syncIdeaList(copy)
            post(.draftsChanged)
        }
        post(.externalIdeasImported)
        post(.libraryDidChange)
        return applied
    }

    /// Commit one remote batch without echoing it to either sync service.
    @discardableResult
    func applyCloudChanges(upserting lists: [IdeaList], deleting ids: Set<UUID>, customPrompts: [Prompt],
                           favoritePromptIds: Set<UUID>, starredIdeaKeys: Set<String>,
                           expecting revision: Int64? = nil, checkpoint: Data? = nil) throws -> Bool {
        let accepted = try store.transaction(write: true) { rows in
            try Task.checkCancellation()
            if let revision, try rows.revision() != revision { return false }
            for id in ids { try rows.delete(id: id) }
            for list in lists {
                guard !ids.contains(list.id) else { throw LibraryStore.Failure.invalidData }
                try rows.put(list)
            }
            try rows.replaceMetadata(prompts: customPrompts, favorites: favoritePromptIds, stars: starredIdeaKeys)
            if let checkpoint { try rows.set(checkpoint, for: .checkpoint) }
            try Task.checkCancellation()
            return true
        }
        guard accepted else { return false }
        post(.draftsChanged)
        post(.completedListsChanged)
        post(.externalIdeasImported, ids: ids.union(lists.map(\.id)))
        return true
    }

    @discardableResult
    func clearAll() -> Bool {
        guard perform({ try store.transaction(write: true) { try $0.clear() } }) != nil else { return false }
        sync.cancelPendingWrites()
        for key in LibraryStore.Key.legacy { defaults.removeObject(forKey: key.rawValue) }
        post(.draftsChanged)
        post(.completedListsChanged)
        post(.libraryDidChange)
        return true
    }

    func loadStarredIdeaKeys() -> Set<String> {
        perform { try store.transaction { try $0.metadata(.stars) ?? [] } } ?? []
    }

    func saveStarredIdeaKeys(_ keys: Set<String>) {
        guard perform({ try store.transaction(write: true) { try $0.set(keys, for: .stars) } }) != nil else { return }
        post(.completedListsChanged)
        post(.libraryDidChange)
    }

    func loadFavoritePromptIds() -> Set<UUID> {
        perform { try store.transaction { try $0.metadata(.favorites) ?? [] } } ?? []
    }

    func saveFavoritePromptIds(_ ids: Set<UUID>) {
        guard perform({ try store.transaction(write: true) { try $0.set(ids, for: .favorites) } }) != nil else { return }
        post(.libraryDidChange)
    }

    func loadCustomPrompts() -> [Prompt] {
        perform { try store.transaction { try $0.metadata(.prompts) ?? [] } } ?? []
    }

    func saveCustomPrompt(_ prompt: Prompt) {
        updatePrompts { prompts in
            if !prompts.contains(where: { $0.text == prompt.text }) { prompts.append(prompt) }
        }
    }

    func deleteCustomPrompt(withId id: UUID) {
        updatePrompts { $0.removeAll { $0.id == id } }
    }

    private func updatePrompts(_ update: (inout [Prompt]) -> Void) {
        let changed = perform {
            try store.transaction(write: true) { rows in
                let current: [Prompt] = try rows.metadata(.prompts) ?? []
                var updated = current
                update(&updated)
                guard updated != current else { return false }
                try rows.set(updated, for: .prompts)
                return true
            }
        }
        if changed == true { post(.libraryDidChange) }
    }
}

extension Notification.Name {
    static let draftsChanged = Notification.Name("draftsChanged")
    static let completedListsChanged = Notification.Name("completedListsChanged")
    static let externalIdeasImported = Notification.Name("externalIdeasImported")
    static let libraryDidChange = Notification.Name("libraryDidChange")
    static let libraryWriteFailed = Notification.Name("libraryWriteFailed")
}
