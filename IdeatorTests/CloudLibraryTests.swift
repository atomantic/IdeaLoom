import XCTest
@testable import Ideator

final class CloudLibraryTests: XCTestCase {
    func testLegacyLibraryRestoresWithStableIdentity() async throws {
        let server = TestCloud()
        let prompt = Prompt(text: "A favorite", category: .personalDevelopment)
        let draft = IdeaList(prompt: prompt, ideas: ["draft"])
        var list = IdeaList(prompt: prompt, ideas: ["done"], isComplete: true)
        list.completedAt = Date(timeIntervalSince1970: 100)
        let first = Device()
        let second = Device()
        defer { first.cleanup(); second.cleanup() }
        for (key, value) in [("ideator_completed", [list]), ("ideator_drafts", [draft])] {
            first.defaults.set(try JSONEncoder().encode(value), forKey: key)
        }
        first.defaults.set(try JSONEncoder().encode([prompt]), forKey: "custom_prompts")
        first.defaults.set(try JSONEncoder().encode([prompt.id]), forKey: "favorite_prompt_ids")
        first.defaults.set(try JSONEncoder().encode(["star"]), forKey: "starred_idea_keys")
        try await first.sync(server)
        try await second.sync(server)
        try await second.sync(server)
        let restored = try second.store.librarySnapshot()
        XCTAssertEqual(restored.completed.map(\.id), [list.id])
        XCTAssertEqual(restored.completed.first?.completionDate, list.completedAt)
        XCTAssertEqual(restored.drafts.map(\.id), [draft.id])
        XCTAssertEqual(restored.customPrompts, [prompt])
        XCTAssertEqual(restored.favoritePromptIds, [prompt.id])
        XCTAssertEqual(restored.starredIdeaKeys, ["star"])
        let count = await server.writes
        XCTAssertEqual(count, 5)
    }

    func testTwoOfflineEditsKeepOneDeterministicConflictDraft() async throws {
        let a = Device(), b = Device(), server = TestCloud()
        defer { a.cleanup(); b.cleanup() }
        var list = IdeaList(prompt: Prompt(text: "Start", category: .creative), ideas: ["Original"])
        a.store.saveDraft(list)
        try await a.sync(server)
        try await b.sync(server)
        list.ideas = ["First"]
        a.store.saveDraft(list)
        list.ideas = ["Second"]
        b.store.saveDraft(list)
        try await a.sync(server)
        try await b.sync(server)
        try await a.sync(server)
        try await b.sync(server)
        for device in [a, b] {
            XCTAssertEqual(device.store.loadList(id: list.id)?.ideas, ["First"])
            XCTAssertEqual(device.store.loadDrafts().count, 2)
            XCTAssertEqual(device.store.loadDrafts().first { $0.id != list.id }?.ideas, ["Second"])
        }
        XCTAssertEqual(Set(a.store.loadDrafts().map(\.id)), Set(b.store.loadDrafts().map(\.id)))
        let count = await server.writes
        XCTAssertEqual(count, 3)
    }

    func testDeleteBeatsOfflineEditAndOldBackupInEitherOrder() async throws {
        for deleteFirst in [true, false] {
            let a = Device(), b = Device(), restored = Device(), server = TestCloud()
            defer { a.cleanup(); b.cleanup(); restored.cleanup() }
            var list = IdeaList(prompt: Prompt(text: "Remove", category: .creative), ideas: ["Original"])
            a.store.saveDraft(list)
            restored.store.saveDraft(list)
            try await a.sync(server)
            try await b.sync(server)
            a.store.deleteDraft(withId: list.id)
            list.ideas = ["Offline"]
            b.store.saveDraft(list)
            if !deleteFirst { try await b.sync(server) }
            try await a.sync(server)
            try await b.sync(server)
            try await restored.sync(server)
            for device in [a, b, restored] { XCTAssertTrue(device.store.loadDrafts().isEmpty) }
        }
    }

    func testFailedUploadAndAccountChangesLeaveLibraryUsable() async throws {
        let device = Device(), server = TestCloud()
        defer { device.cleanup() }
        device.store.saveStarredIdeaKeys(["Mine"])
        await server.configure(.quota)
        do { try await device.sync(server); XCTFail("Quota error expected") } catch TestCloud.Failure.quota {}
        await server.configure(.signedOut)
        do { try await device.sync(server); XCTFail("Signed out") } catch CloudFailure.signedOut {}
        device.store.saveStarredIdeaKeys(["Mine", "Offline"])
        await server.configure(.otherAccount)
        do { try await device.sync(server); XCTFail("Account changed") } catch CloudFailure.accountChanged {}
        let before = await server.writes
        XCTAssertEqual(before, 0)
        XCTAssertEqual(device.store.loadStarredIdeaKeys(), ["Mine", "Offline"])
        await server.configure(nil)
        try await device.sync(server)
        let after = await server.writes
        XCTAssertEqual(after, 2)
    }

    func testLostAcknowledgementFollowedByDeletionDoesNotRestoreItem() async throws {
        let device = Device(), server = TestCloud()
        defer { device.cleanup() }
        device.store.saveStarredIdeaKeys(["Already sent"])
        await server.configure(.disconnected)
        do { try await device.sync(server); XCTFail("Connection lost") } catch TestCloud.Failure.disconnected {}
        device.store.saveStarredIdeaKeys([])
        await server.configure(nil)
        try await device.sync(server)
        try await device.sync(server)
        XCTAssertTrue(device.store.loadStarredIdeaKeys().isEmpty)
        let count = await server.writes
        XCTAssertEqual(count, 2)
    }

    func testTombstoneCanBeExplicitlyFavoritedAgain() async throws {
        let device = Device(), server = TestCloud(), id = UUID()
        defer { device.cleanup() }
        for set: Set<UUID> in [[id], [], [id]] {
            device.store.saveFavoritePromptIds(set)
            try await device.sync(server)
        }
        let count = await server.writes
        XCTAssertEqual(count, 3)
        XCTAssertEqual(device.store.loadFavoritePromptIds(), [id])
    }

    func testLocalClearDoesNotUploadDeletionsOrSilentlyRebind() async throws {
        let device = Device(), server = TestCloud()
        defer { device.cleanup() }
        device.store.saveStarredIdeaKeys(["Keep in iCloud"])
        try await device.sync(server)
        XCTAssertTrue(device.store.clearAll())
        do { try await device.sync(server, allowBinding: false); XCTFail("Must opt in again") }
        catch CloudFailure.unbound {}
        try await device.sync(server)
        XCTAssertEqual(device.store.loadStarredIdeaKeys(), ["Keep in iCloud"])
        let count = await server.writes
        XCTAssertEqual(count, 1)
    }

    func testCloudAndVaultConvergeWithoutEchoOrResurrection() async throws {
        let a = Device(), b = Device(), server = TestCloud()
        defer { a.cleanup(); b.cleanup() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        b.vault = ObsidianSyncManager(defaults: b.defaults, localFolder: folder)
        b.vault.isEnabled = true
        defer { b.vault.isEnabled = false }
        func flushVault() async {
            _ = await withCheckedContinuation { continuation in
                b.vault.syncAll { continuation.resume(returning: $0) }
            }
        }
        let list = IdeaList(prompt: Prompt(text: "Mirror", category: .creative), ideas: ["Original"])
        a.store.saveDraft(list)
        try await a.sync(server)
        try await b.sync(server)
        await flushVault()
        let notes = folder.appendingPathComponent("Idea Loom")
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: notes, includingPropertiesForKeys: nil).first)
        let markdown = try String(contentsOf: file, encoding: .utf8)
        try markdown.replacingOccurrences(of: "Original", with: "Edited").write(to: file, atomically: true, encoding: .utf8)
        await flushVault()
        try await b.sync(server)
        try await a.sync(server)
        XCTAssertEqual(a.store.loadList(id: list.id)?.ideas, ["Edited"])
        await flushVault()
        try await b.sync(server)
        let edits = await server.writes
        XCTAssertEqual(edits, 2)

        // Leave an independently edited note intact when a cloud tombstone arrives.
        try markdown.replacingOccurrences(of: "Original", with: "Unsynced").write(to: file, atomically: true, encoding: .utf8)
        a.store.deleteDraft(withId: list.id)
        try await a.sync(server)
        try await b.sync(server)
        await flushVault()
        try await b.sync(server)
        XCTAssertNil(b.store.loadList(id: list.id))
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("Unsynced"))
        let writes = await server.writes
        XCTAssertEqual(writes, 3)
    }

    func testInterruptedBatchResumesWithoutDuplicatingAcknowledgedRecords() async throws {
        let device = Device(), server = TestCloud()
        defer { device.cleanup() }
        let ids = Set((0..<243).map { _ in UUID() })
        device.store.saveFavoritePromptIds(ids)
        await server.configure(.disconnected)
        do { try await device.sync(server); XCTFail("Interrupted upload") } catch TestCloud.Failure.disconnected {}
        let first = await server.writes
        XCTAssertEqual(first, 100)
        await server.configure(nil)
        try await device.sync(server)
        try await device.sync(server)
        let total = await server.writes
        XCTAssertEqual(total, ids.count)
        XCTAssertEqual(device.store.loadFavoritePromptIds(), ids)
    }

    func testWrongRecordIDFailsBeforeAnyImport() throws {
        let data = try JSONEncoder().encode(CloudItem.star("Do not import"))
        XCTAssertThrowsError(try CloudMerge(local: LibrarySnapshot(), base: [:], incoming: ["star-\(UUID())": data]))
    }

    @MainActor
    func testUnsignedSimulatorNeverContactsCloud() {
        #if targetEnvironment(simulator)
        XCTAssertFalse(CloudSync.shared.available)
        CloudSync.shared.setEnabled(true)
        XCTAssertFalse(CloudSync.shared.enabled)
        XCTAssertFalse(CloudSync.shared.running)
        #endif
    }
}

private final class Device {
    private let name = UUID().uuidString
    lazy var defaults = UserDefaults(suiteName: name)!
    lazy var vault = ObsidianSyncManager(defaults: defaults)
    private var connection: PersistenceManager?
    var store: PersistenceManager {
        if let connection { return connection }
        let opened = PersistenceManager(defaults: defaults, sync: vault)
        connection = opened
        return opened
    }

    func sync(_ database: TestCloud, allowBinding: Bool = true) async throws {
        try await CloudLibrary(database: database, store: store, vault: vault).synchronize(allowBinding: allowBinding)
    }

    func cleanup() {
        connection = nil
        let database = LibraryStore(defaults: defaults).url
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: database.path + suffix)
        }
        defaults.removePersistentDomain(forName: name)
    }
}

private actor TestCloud: CloudDatabase {
    enum Failure: Error { case quota, signedOut, otherAccount, disconnected }
    var failure: Failure?
    var writes = 0
    var records: [String: Data] = [:]
    var log: [String] = []

    func configure(_ failure: Failure?) { self.failure = failure }

    func account() throws -> String {
        if failure == .signedOut { throw CloudFailure.signedOut }
        return failure == .otherAccount ? "different" : "first"
    }

    func changes(since token: Data?) -> CloudDelta {
        let start = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
        let keys = Set(log.dropFirst(start))
        return CloudDelta(records: records.filter { keys.contains($0.key) }, token: Data(String(log.count).utf8))
    }

    func save(_ updates: [String: Data], expecting: [String: Data], account owner: String) throws {
        guard try account() == owner else { throw CloudFailure.accountChanged }
        if failure == .quota { throw Failure.quota }
        for key in updates.keys {
            let actual = try records[key].map { try CloudItem.digest($0, key: key) }
            guard actual == expecting[key] else { throw CloudFailure.stale }
        }
        writes += updates.count
        log.append(contentsOf: updates.keys)
        records.merge(updates) { _, new in new }
        if failure == .disconnected { throw Failure.disconnected }
    }
}
