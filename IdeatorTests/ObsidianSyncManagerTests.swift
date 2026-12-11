import XCTest
@testable import Ideator

@MainActor
final class ObsidianSyncManagerTests: XCTestCase {
    private let suite = "vault-" + UUID().uuidString
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var folder: URL { root.appendingPathComponent("Idea Loom") }
    private var defaults: UserDefaults!
    private var sync: ObsidianSyncManager!
    private var storage: PersistenceManager!
    private let prompt = Prompt(text: "Look / again", category: .creative)

    override func setUpWithError() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        sync = ObsidianSyncManager(defaults: defaults, localFolder: root)
        storage = PersistenceManager(defaults: defaults, sync: sync)
        sync.isEnabled = true
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        sync.isEnabled = false
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    private func syncNow() async -> ObsidianSyncManager.SyncResult {
        await withCheckedContinuation { continuation in
            sync.syncAll { result in
                XCTAssertTrue(Thread.isMainThread)
                continuation.resume(returning: result)
            }
        }
    }

    private func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }

    private func replace(_ before: String, with after: String, in file: URL) throws {
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains(before))
        try text.replacingOccurrences(of: before, with: after).write(to: file, atomically: true, encoding: .utf8)
    }

    func testTwoListsWithSameNameSurviveSyncAndSingleDelete() async throws {
        let first = IdeaList(prompt: prompt, ideas: ["One"], isComplete: true)
        let second = IdeaList(prompt: prompt, ideas: ["Two"], createdDate: first.createdDate)
        storage.saveCompleted(first)
        storage.saveDraft(second)
        let result = await syncNow()
        XCTAssertEqual(result.synced, 2)
        XCTAssertEqual(try files().count, 2)
        storage.deleteDraft(withId: second.id)
        _ = await syncNow()
        XCTAssertEqual(try files().count, 1)
        let remaining = try XCTUnwrap(files().first)
        XCTAssertTrue(try String(contentsOf: remaining, encoding: .utf8).contains(first.id.uuidString))
    }

    func testExternalEditRoundTripsMultilineTextWithLongFilename() async throws {
        let long = Prompt(text: String(repeating: "🚲", count: 130), category: .creative)
        let list = IdeaList(prompt: long, ideas: ["One\n2. still one", "Two"])
        storage.saveDraft(list)
        _ = await syncNow()
        let file = try XCTUnwrap(files().first)
        try replace("2. Two", with: "2. Edited", in: file)
        let result = await syncNow()
        XCTAssertEqual(result.synced, 1, result.message)
        XCTAssertEqual(storage.loadDrafts().first?.ideas, ["One\n2. still one", "Edited"])
    }

    func testConflictingLocalAndExternalEditsPreserveBothAcrossRetry() async throws {
        var list = IdeaList(prompt: prompt, ideas: ["Original"])
        storage.saveDraft(list)
        _ = await syncNow()
        let file = try XCTUnwrap(files().first)
        try replace("Original", with: "Remote", in: file)
        list.ideas = ["Local"]
        storage.saveDraft(list)
        for _ in 0..<2 {
            let result = await syncNow()
            XCTAssertEqual(result.conflicts, 1)
            XCTAssertEqual(result.synced, 0)
        }
        XCTAssertEqual(storage.loadDrafts().first?.ideas, ["Local"])
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("Remote"))
    }

    func testUnsupportedBodyAndUnrelatedNotesSurviveCleanup() async throws {
        storage.saveDraft(IdeaList(prompt: prompt, ideas: ["Keep"]))
        _ = await syncNow()
        let file = try XCTUnwrap(files().first)
        try replace("1. Keep", with: "1. Partial\n- Unsupported", in: file)
        let unrelated = folder.appendingPathComponent("personal.md")
        try "Unrelated".write(to: unrelated, atomically: true, encoding: .utf8)
        let result = await syncNow()
        XCTAssertEqual(result.conflicts, 1)
        XCTAssertEqual(storage.loadDrafts().first?.ideas, ["Keep"])
        storage.saveDraft(IdeaList(prompt: Prompt(text: "Second", category: .creative)))
        _ = await syncNow()
        sync.isEnabled = false
        let failures = await withCheckedContinuation { c in sync.deleteAllVaultFiles { c.resume(returning: $0) } }
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(Set(try files().map(\.lastPathComponent)), [file.lastPathComponent, unrelated.lastPathComponent])
    }

    func testFailureIsNotReportedAsSuccessfulAndPendingWriteSurvivesRelaunch() async throws {
        try "Blocked".write(to: folder, atomically: true, encoding: .utf8)
        storage.saveDraft(IdeaList(prompt: prompt, ideas: ["Retry me"]))
        let failed = await syncNow()
        XCTAssertEqual(failed.failed, 1)
        XCTAssertEqual(failed.synced, 0)
        let next = ObsidianSyncManager(defaults: defaults, localFolder: root)
        sync.cancelPendingWrites()
        _ = await withCheckedContinuation { c in sync.folderDisplayName { c.resume(returning: $0) } }
        try FileManager.default.removeItem(at: folder)
        next.importExternalChangesIfNeeded()
        // A display-name lookup is ordered after foreground processing on the same queue.
        _ = await withCheckedContinuation { c in next.folderDisplayName { c.resume(returning: $0) } }
        XCTAssertEqual(try files().count, 1)
    }

    func testExtraFrontmatterIsNeverAcknowledgedForReplacement() async throws {
        storage.saveDraft(IdeaList(prompt: prompt, ideas: ["Keep"]))
        _ = await syncNow()
        let file = try XCTUnwrap(files().first)
        try replace("tags:", with: "owner: personal\ntags:", in: file)
        for _ in 0..<2 {
            let result = await syncNow()
            XCTAssertEqual(result.conflicts, 1)
        }
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("owner: personal"))
    }

    func testForegroundImportReadsQuickEditsAndKeepsTheSameFile() async throws {
        storage.saveDraft(IdeaList(prompt: prompt, ideas: ["Before"]))
        _ = await syncNow()
        let file = try XCTUnwrap(files().first)
        let originalDate = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        try replace("1. Before", with: "1. After", in: file)
        try FileManager.default.setAttributes([.modificationDate: originalDate.addingTimeInterval(0.5)], ofItemAtPath: file.path)
        sync.importExternalChangesIfNeeded()
        _ = await withCheckedContinuation { c in sync.folderDisplayName { c.resume(returning: $0) } }
        XCTAssertEqual(storage.loadDrafts().first?.ideas, ["After"])
        XCTAssertEqual(try files().count, 1)
    }

    func testDisabledSyncNeverCreatesFiles() async throws {
        sync.isEnabled = false
        storage.saveDraft(IdeaList(prompt: prompt, ideas: ["Local only"]))
        let result = await syncNow()
        XCTAssertEqual(result.synced, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testStaleImportCannotReplaceANewerLocalChange() {
        sync.isEnabled = false
        let original = IdeaList(prompt: prompt, ideas: ["Original"])
        var newer = original
        newer.ideas = ["New"]
        storage.saveDraft(newer)
        let applied = storage.applyImportedIdeas([original.id: ["Old"]], expecting: [original.id: original])
        XCTAssertTrue(applied.isEmpty)
        XCTAssertEqual(storage.loadDrafts().first?.ideas, ["New"])
    }
}
