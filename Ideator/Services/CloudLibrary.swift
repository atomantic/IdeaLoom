import CloudKit
import Foundation
import Observation

private struct CloudCheckpoint: Codable {
    let account: String
    var token: Data?
    var server: [String: Data] = [:]
    var pending: [String: Data] = [:]

    func encoded() throws -> Data {
        try PropertyListEncoder().encode(self)
    }
}

/// One pass always pulls before it uploads. No network work holds a SQLite lock.
actor CloudLibrary {
    let database: CloudDatabase
    let store: PersistenceManager
    let vault: ObsidianSyncManager

    init(database: CloudDatabase, store: PersistenceManager, vault: ObsidianSyncManager) {
        self.database = database
        self.store = store
        self.vault = vault
    }

    func synchronize(allowBinding: Bool) async throws {
        let account = try await database.account()
        var checkpoint = CloudCheckpoint(account: account)
        if let data = try store.cloudCheckpoint() {
            checkpoint = try PropertyListDecoder().decode(CloudCheckpoint.self, from: data)
            guard checkpoint.account == account else { throw CloudFailure.accountChanged }
        } else {
            guard allowBinding else { throw CloudFailure.unbound }
            try store.saveCloudCheckpoint(checkpoint.encoded())
        }
        let delta = try await database.changes(since: checkpoint.token)
        guard try await database.account() == account else { throw CloudFailure.accountChanged }
        try Task.checkCancellation()
        // A connection can fail after the server committed. Recover that acknowledgement
        // before classifying an intervening local edit or deletion as a conflict.
        for (key, digest) in checkpoint.pending {
            if let data = delta.records[key], try CloudItem.digest(data, key: key) == digest {
                checkpoint.server[key] = digest
            }
        }
        checkpoint.pending = [:]
        let (snapshot, revision) = try store.versionedSnapshot()
        let plan = try CloudMerge(local: snapshot, base: checkpoint.server, incoming: delta.records)
        try Task.checkCancellation()
        checkpoint.server = plan.server
        checkpoint.token = delta.token
        if plan.changed {
            let removed = Set(plan.removals.map(\.id))
            guard try store.applyCloudChanges(upserting: plan.upserts, deleting: removed, customPrompts: plan.prompts,
                                              favoritePromptIds: plan.favorites, starredIdeaKeys: plan.stars,
                                              expecting: revision, checkpoint: checkpoint.encoded()) else { throw CloudFailure.stale }
            for list in plan.upserts { vault.syncIdeaList(list) }
            for list in plan.removals { vault.deleteFile(for: list) }
        } else {
            try store.saveCloudCheckpoint(checkpoint.encoded())
        }
        var remaining = plan.uploads
        while !remaining.isEmpty {
            var batch: [String: Data] = [:]
            var size = 0
            while let (key, bytes) = remaining.first, batch.count < 100 {
                if !batch.isEmpty && size + bytes.count > 900_000 { break }
                batch[key] = remaining.removeValue(forKey: key)
                size += bytes.count
                checkpoint.pending[key] = try CloudItem.digest(bytes, key: key)
            }
            try store.saveCloudCheckpoint(checkpoint.encoded())
            try await database.save(batch, expecting: checkpoint.server, account: account)
            checkpoint.server.merge(checkpoint.pending) { _, new in new }
            checkpoint.pending = [:]
            try store.saveCloudCheckpoint(checkpoint.encoded())
        }
    }
}

@MainActor @Observable final class CloudSync {
    static let shared = CloudSync()
    private let enabledKey = "cloud_library_enabled"
    private var canBind = false
    private var worker: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var again = false
    private(set) var enabled = false
    private(set) var running = false
    private(set) var status = "Off"
    let available: Bool

    private init() {
        #if targetEnvironment(simulator)
        available = false
        #else
        available = AppEnvironment.uiTestID == nil
            && Bundle.main.object(forInfoDictionaryKey: "IdeaLoomCloudKitEnabled") as? String == "YES"
            && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        #endif
        enabled = available && UserDefaults.app.bool(forKey: enabledKey)
        if enabled { status = "Waiting to sync" }
    }

    func setEnabled(_ value: Bool) {
        guard !value || available else { return }
        canBind = value
        enabled = value
        UserDefaults.app.set(value, forKey: enabledKey)
        if value { syncNow() } else {
            worker?.cancel()
            debounce?.cancel()
            again = false
            status = "Off"
        }
    }

    func localChange() {
        guard enabled else { return }
        debounce?.cancel()
        debounce = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            syncNow()
        }
    }

    func accountChanged() {
        guard enabled else { return }
        worker?.cancel()
        syncNow()
    }

    func syncNow() {
        guard enabled else { return }
        if running { again = true; return }
        let allowBinding = canBind
        canBind = false
        running = true
        status = "Syncing…"
        worker = Task {
            defer {
                running = false
                worker = nil
                if again { again = false; syncNow() }
            }
            let engine = CloudLibrary(database: PrivateCloudDatabase(), store: .shared, vault: .shared)
            do {
                try await engine.synchronize(allowBinding: allowBinding)
                try Task.checkCancellation()
                status = "Synced " + Date.now.formatted(date: .abbreviated, time: .shortened)
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case CloudFailure.unbound:
                    setEnabled(false)
                    status = "Confirm sync again to link this library with iCloud."
                case CloudFailure.signedOut:
                    status = "Sign in to iCloud on this device, then retry."
                case CloudFailure.accountChanged:
                    status = "Sync paused. Sign back in to the original iCloud account to continue."
                case let cloud as CKError where cloud.code == .quotaExceeded:
                    status = "Your iCloud storage is full. Free up space and retry."
                case CloudFailure.stale:
                    status = "The library changed during sync. Retry to merge the changes."
                default:
                    status = "Couldn’t sync. Your library is still on this device. Check your connection and retry."
                }
            }
        }
    }
}
