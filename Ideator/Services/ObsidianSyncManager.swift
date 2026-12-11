import Foundation
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "net.shadowpuppet.ideator", category: "ObsidianSyncManager")

/// Serializes vault access, including security-scoped bookmarks and file coordination.
/// Callers never wait on the sync queue.
final class ObsidianSyncManager {
    static let shared = ObsidianSyncManager()

    struct SyncResult {
        var synced = 0
        var failed = 0
        var conflicts = 0
        var message: String {
            if failed > 0 || conflicts > 0 {
                var text = "Synced \(synced) lists."
                if conflicts > 0 {
                    text += " \(conflicts) conflicting or unreadable notes were left untouched. Compare the numbered ideas in the vault with your local lists before retrying."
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
            persistPending()
        }
    }

    func deleteFile(for list: IdeaList) {
        queue.async { [self] in
            pending.remove(list.id)
            persistPending()
            if isEnabled { _ = removeMirrors(only: list.id) }
        }
    }

    func deleteAllVaultFiles(completion: @escaping (Int) -> Void) {
        queue.async { [self] in
            pending.removeAll()
            persistPending()
            let failures = removeMirrors(only: nil)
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
                    } catch { failures += 1 }
                }
            }
            try saveRevisions(revisions)
        } catch { failures += 1 }
        return failures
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
    private func run(_ mode: Mode) -> SyncResult {
        guard isEnabled else { return SyncResult(failed: 1) }
        let storage = PersistenceManager(defaults: defaults, sync: self)
        var lists = storage.loadDrafts()
        // Older builds marked drafts complete as soon as they reached their target.
        for index in lists.indices { lists[index].isComplete = false }
        if mode != .pending || !pending.isSubset(of: lists.map(\.id)) {
            lists += storage.loadCompleted()
        }
        if mode == .pending { lists.removeAll { !pending.contains($0.id) } }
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
                        switch try vault.reconcile(list, revision: revisions[list.id], exporting: exporting) {
                        case .unchanged: continue
                        case .saved(let revision):
                            revisions[list.id] = revision
                            changed = true
                            result.synced += 1
                            pending.remove(list.id)
                        case .imported(let ideas, let revision):
                            expected[list.id] = list
                            imports[list.id] = ideas
                            incoming[list.id] = revision
                        }
                    } catch VaultMirror.Failure.conflict {
                        result.conflicts += 1
                    } catch {
                        result.failed += 1
                        logger.error("Vault operation failed: \(error.localizedDescription)")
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
                        changed = true
                    }
                    result.synced += accepted.count
                    result.conflicts += imports.count - accepted.count
                }
                if changed { try saveRevisions(revisions) }
            }
        } catch {
            result.failed += max(1, lists.count - result.synced - result.conflicts - result.failed)
            logger.error("Vault unavailable: \(error.localizedDescription)")
        }
        persistPending()
        if result.failed > 0 || result.conflicts > 0 {
            defaults.set(result.message, forKey: "obsidian_sync_warning")
        } else if mode == .all {
            defaults.removeObject(forKey: "obsidian_sync_warning")
        }
        return result
    }
}
