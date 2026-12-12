import Foundation
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "net.shadowpuppet.ideator", category: "ObsidianSyncManager")

/// Serializes vault access, including security-scoped bookmarks and file coordination.
/// Callers never wait on the sync queue.
final class ObsidianSyncManager {
    static let shared = ObsidianSyncManager(defaults: .app, localFolder: AppEnvironment.testVault)

    struct SyncResult {
        var synced = 0
        var failed = 0
        var conflicts = 0
        var message: String {
            if failed > 0 || conflicts > 0 {
                var text = "Synced \(synced) lists."
                if conflicts > 0 {
                    let notes = conflicts == 1 ? "note was" : "notes were"
                    text += " \(conflicts) conflicting or unreadable \(notes) left untouched. Open Review Sync Issues to compare versions."
                }
                if failed > 0 { text += " \(failed) failed. Check folder access and available storage, then retry." }
                return text
            }
            return synced == 0 ? "No idea lists to sync yet." : "Synced \(synced) idea list\(synced == 1 ? "" : "s") with your vault."
        }
    }

    private let bookmarkKey = "obsidian_folder_bookmark"
    private let enabledKey = "obsidian_sync_enabled"
    private let revisionKey = "obsidian_revisions"
    private let legacyKey = "obsidian_write_timestamps"
    private let retryKey = "obsidian_pending"
    private let defaults: UserDefaults
    private let localFolder: URL?
    private let queue = DispatchQueue(label: "net.shadowpuppet.ideator.obsidian-sync", qos: .utility)

    // Queue-confined. Store only IDs so bursts are rendered once and retries
    // always read the most recent local version, even after relaunch.
    private var pending: Set<UUID>
    private var flushScheduled = false

    init(defaults: UserDefaults = .standard, localFolder: URL? = nil) {
        self.defaults = defaults
        self.localFolder = localFolder
        reviews = defaults.data(forKey: Self.reviewsKey).flatMap { try? JSONDecoder().decode(Reviews.self, from: $0) } ?? [:]
        pending = Set((defaults.stringArray(forKey: retryKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: enabledKey) }
        set { defaults.set(newValue, forKey: enabledKey) }
    }

    func folderDisplayName(completion: @escaping (String?) -> Void) {
        queue.async { [self] in
            let name = resolveBookmark()?.lastPathComponent
            DispatchQueue.main.async { completion(name) }
        }
    }

    func saveBookmark(for url: URL, completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            let sameVault = resolveBookmark()?.standardizedFileURL == url.standardizedFileURL
            let saved = storeBookmark(url)
            if saved && !sameVault {
                // The previous vault's baseline must never authorize changes here.
                defaults.removeObject(forKey: revisionKey)
                defaults.removeObject(forKey: legacyKey)
                reviews.removeAll()
                saveReviews()
                pending.removeAll()
                persistPending()
            }
            DispatchQueue.main.async { completion(saved) }
        }
    }

    private func storeBookmark(_ url: URL) -> Bool {
        guard url.startAccessingSecurityScopedResource() else { return false }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            defaults.set(data, forKey: bookmarkKey)
            return true
        } catch {
            logger.error("Bookmark save failed: \(error.localizedDescription)")
            return false
        }
    }

    private func resolveBookmark() -> URL? {
        if let localFolder { return localFolder }
        guard let data = defaults.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale { _ = storeBookmark(url) }
        return url
    }

    private func withVault(_ action: (VaultMirror) throws -> Void) throws {
        guard let url = resolveBookmark() else { throw VaultMirror.Failure.inaccessible }
        if localFolder == nil && !url.startAccessingSecurityScopedResource() { throw VaultMirror.Failure.inaccessible }
        defer { if localFolder == nil { url.stopAccessingSecurityScopedResource() } }
        let folder = url.appendingPathComponent("Idea Loom", isDirectory: true)
        let legacy = defaults.dictionary(forKey: legacyKey) as? [String: Double] ?? [:]
        try action(VaultMirror(folder: folder, legacyWrites: legacy))
    }

    private func persistPending() {
        defaults.set(pending.map(\.uuidString), forKey: retryKey)
    }

    func syncIdeaList(_ list: IdeaList) {
        guard isEnabled else { return }
        queue.async { [self] in
            if pending.insert(list.id).inserted { persistPending() }
            guard !flushScheduled else { return }
            flushScheduled = true
            queue.asyncAfter(deadline: .now() + .milliseconds(750)) { [self] in
                flushScheduled = false
                if !pending.isEmpty { run(.pending) }
            }
        }
    }

    func cancelPendingWrites() {
        queue.async { [self] in
            pending.removeAll()
            reviews.removeAll()
            saveReviews()
            persistPending()
        }
    }

    func deleteFile(for list: IdeaList) {
        queue.async { [self] in
            pending.remove(list.id)
            if reviews.removeValue(forKey: list.id) != nil {
                saveReviews()
            }
            persistPending()
            if isEnabled { _ = removeMirrors(only: list.id) }
        }
    }

    func deleteAllVaultFiles(completion: @escaping (Int) -> Void) {
        queue.async { [self] in
            pending.removeAll()
            persistPending()
            let failures = removeMirrors(only: nil)
            saveReviews()
            DispatchQueue.main.async { completion(failures) }
        }
    }

    private typealias Revisions = [UUID: VaultMirror.Revision]

    private func loadRevisions() throws -> Revisions {
        guard let data = defaults.data(forKey: revisionKey) else { return [:] }
        return try JSONDecoder().decode(Revisions.self, from: data)
    }

    private func saveRevisions(_ revisions: Revisions) throws {
        defaults.set(try JSONEncoder().encode(revisions), forKey: revisionKey)
    }

    private func removeMirrors(only id: UUID?) -> Int {
        var failures = 0
        do {
            var revisions = try loadRevisions()
            try withVault { vault in
                for (key, revision) in revisions where id == nil || key == id {
                    do {
                        try vault.remove(revision)
                        revisions.removeValue(forKey: key)
                        reviews.removeValue(forKey: key)
                    } catch { failures += 1 }
                }
            }
            try saveRevisions(revisions)
        } catch { failures += 1 }
        return failures
    }

    // MARK: - Conflict review

    static let reviewsKey = "obsidian_reviews"
    private typealias Reviews = [UUID: ObsidianReview.Pending]
    private var reviews: Reviews

    private func flag(_ id: UUID, _ issue: ObsidianReview.Issue) {
        if reviews[id] == nil { reviews[id] = .init(issue: issue) }
        reviews[id]?.issue = issue
        if issue == .divergent { reviews[id]?.requiresConfirmation = true }
    }

    private func saveReviews() {
        if reviews.isEmpty {
            defaults.removeObject(forKey: Self.reviewsKey)
            defaults.removeObject(forKey: "obsidian_sync_warning")
        } else if let data = try? JSONEncoder().encode(reviews) {
            defaults.set(data, forKey: Self.reviewsKey)
            let warning = reviews.count == 1 ? "1 note needs attention." : "\(reviews.count) notes need attention."
            defaults.set(warning, forKey: "obsidian_sync_warning")
        }
    }

    private func onQueue<Value>(_ work: @escaping () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    func reviewSummaries() async -> [ObsidianReview.Summary] {
        await onQueue { [self] in
            guard isEnabled, !reviews.isEmpty else { return [] }
            let revisions = try? loadRevisions()
            let storage = PersistenceManager(defaults: defaults, sync: self)
            return storage.loadLists(ids: Set(reviews.keys)).compactMap { list -> ObsidianReview.Summary? in
                guard let record = reviews[list.id] else { return nil }
                let revision = revisions?[list.id]
                return .init(id: list.id, title: list.prompt.formattedTitle, issue: record.issue,
                             lastSynced: revision?.syncedAt)
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    func review(id: UUID) async -> ObsidianReview? {
        await onQueue { [self] in
            let storage = PersistenceManager(defaults: defaults, sync: self)
            guard isEnabled, let record = reviews[id], let local = storage.loadList(id: id) else { return nil }
            var preview: ObsidianReview.Preview?
            var issue: ObsidianReview.Issue = .divergent
            do {
                let revision = try loadRevisions()[id]
                try withVault { vault in
                    preview = try vault.preview(local, revision: revision)
                }
            } catch VaultMirror.Failure.conflict(let reason) {
                issue = reason
            } catch {
                issue = .unavailable
            }
            // A restored file can already match the local list. Leave matching
            // versions for an ordinary sync instead of offering replacement.
            if preview?.ideas == local.ideas { issue = .matching }
            if record.issue != issue {
                flag(id, issue)
                saveReviews()
            }
            return ObsidianReview(token: record.token, local: local, issue: issue, preview: preview,
                                  choice: record.versions == preview?.versions ? record.choice : nil)
        }
    }

    /// Persist a selection without granting permission to apply it on relaunch.
    func select(_ choice: ObsidianReview.Choice, for review: ObsidianReview) {
        queue.async { [self] in
            let id = review.local.id
            guard isEnabled, reviews[id]?.token == review.token, let preview = review.preview else { return }
            reviews[id]?.choice = choice
            reviews[id]?.versions = preview.versions
            saveReviews()
        }
    }

    func resolve(_ review: ObsidianReview, keeping choice: ObsidianReview.Choice) async -> ObsidianReview.Resolution {
        await onQueue { [self] in
            let id = review.local.id
            guard isEnabled, reviews[id]?.token == review.token, let preview = review.preview,
                  preview.ideas != review.local.ideas else { return .changed }
            let storage = PersistenceManager(defaults: defaults, sync: self)
            do {
                var revisions = try loadRevisions()
                try withVault { vault in
                    revisions[id] = try vault.resolve(review, keepingLocal: choice == .local) { [self] in
                        DispatchQueue.main.sync {
                            guard isEnabled, let current = storage.loadList(id: id),
                                  current.ideas == review.local.ideas, current.modifiedDate == review.local.modifiedDate,
                                  current.prompt == review.local.prompt, current.isComplete == review.local.isComplete,
                                  current.createdDate == review.local.createdDate, current.completedAt == review.local.completedAt
                            else { return false }
                            guard choice != .local else { return true }
                            let copy = choice == .both ? IdeaList(prompt: current.prompt, ideas: current.ideas) : nil
                            return storage.applyImportedIdeas([id: preview.ideas], expecting: [id: current],
                                                              savingCopy: copy).contains(id)
                        }
                    }
                }
                try saveRevisions(revisions)
                pending.remove(id)
                reviews.removeValue(forKey: id)
                persistPending()
                saveReviews()
                return .resolved
            } catch VaultMirror.Failure.conflict {
                return .changed
            } catch {
                flag(id, .unavailable)
                saveReviews()
                return .unavailable
            }
        }
    }

    func retryReview(id: UUID) async {
        await onQueue { [self] in
            guard reviews[id] != nil else { return }
            _ = run(.all, only: id)
        }
    }

    func syncAll(completion: @escaping (SyncResult) -> Void) {
        queue.async { [self] in
            let result = run(.all)
            DispatchQueue.main.async { completion(result) }
        }
    }

    func importExternalChangesIfNeeded() {
        guard isEnabled else { return }
        queue.async { [self] in run(.foreground) }
    }

    private enum Mode { case pending, foreground, all }

    @discardableResult
    private func run(_ mode: Mode, only id: UUID? = nil) -> SyncResult {
        guard isEnabled else { return SyncResult(failed: 1) }
        let storage = PersistenceManager(defaults: defaults, sync: self)
        let ids: Set<UUID>? = if let id { [id] } else { mode == .pending ? pending : nil }
        let lists = storage.loadLists(ids: ids)
        let previousReviews = reviews
        var result = SyncResult()
        var imports: [UUID: [String]] = [:]
        var expected: [UUID: IdeaList] = [:]
        var incoming: Revisions = [:]
        do {
            var revisions = try loadRevisions()
            try withVault { vault in
                if mode == .all || !pending.isEmpty {
                    try FileManager.default.createDirectory(at: vault.folder, withIntermediateDirectories: true)
                }
                var changed = false
                for list in lists {
                    guard isEnabled else { throw VaultMirror.Failure.inaccessible }
                    let exporting = mode == .all || pending.contains(list.id)
                    do {
                        switch try vault.reconcile(list, revision: revisions[list.id], exporting: exporting,
                                                   review: reviews[list.id]) {
                        case .unchanged: continue
                        case .saved(let revision):
                            revisions[list.id] = revision
                            changed = true
                            result.synced += 1
                            pending.remove(list.id)
                            reviews.removeValue(forKey: list.id)
                        case .imported(let ideas, let revision):
                            expected[list.id] = list
                            imports[list.id] = ideas
                            incoming[list.id] = revision
                        }
                    } catch VaultMirror.Failure.conflict(let issue) {
                        logger.warning("Vault review needed for \(issue.rawValue, privacy: .public)")
                        flag(list.id, issue)
                        result.conflicts += 1
                    } catch {
                        result.failed += 1
                        flag(list.id, .unavailable)
                    }
                }
                if !imports.isEmpty {
                    // Only this short compare-and-apply step touches live app state.
                    // Do not acknowledge a file if the user edited while iCloud was reading.
                    let accepted = DispatchQueue.main.sync {
                        isEnabled ? storage.applyImportedIdeas(imports, expecting: expected) : []
                    }
                    for id in accepted {
                        revisions[id] = incoming[id]
                        pending.remove(id)
                        reviews.removeValue(forKey: id)
                        changed = true
                    }
                    for id in imports.keys where !accepted.contains(id) {
                        if storage.loadList(id: id) != nil { flag(id, .divergent) }
                    }
                    result.synced += accepted.count
                    result.conflicts += imports.count - accepted.count
                }
                if changed { try saveRevisions(revisions) }
            }
        } catch {
            result.failed += max(1, lists.count - result.synced - result.conflicts - result.failed)
            for id in reviews.keys { flag(id, .unavailable) }
            logger.error("Vault unavailable")
        }
        persistPending()
        if previousReviews != reviews { saveReviews() }
        // Batch totals can cover just one edited list. Keep the count of all
        // outstanding notes until the final one has been resolved.
        if reviews.isEmpty {
            if result.failed > 0 {
                defaults.set(result.message, forKey: "obsidian_sync_warning")
            } else if mode == .all {
                defaults.removeObject(forKey: "obsidian_sync_warning")
            }
        }
        return result
    }
}
