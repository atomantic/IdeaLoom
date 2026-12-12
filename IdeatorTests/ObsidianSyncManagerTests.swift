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
        storage = nil
        let database = LibraryStore(defaults: defaults).url
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: database.path + suffix)
        }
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
        let summaries = await sync.reviewSummaries()
        XCTAssertEqual(summaries.first?.issue, .metadata)
        let id = try XCTUnwrap(summaries.first?.id)
        let review = await sync.review(id: id)
        XCTAssertNil(review?.preview)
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

    private func offlineConflict(completed: Bool = false) async throws -> (ObsidianReview, URL) {
        var list = IdeaList(prompt: prompt, ideas: ["Original"], isComplete: completed)
        if completed { storage.saveCompleted(list) } else { storage.saveDraft(list) }
        _ = await syncNow()
        let file = try XCTUnwrap(files().first)
        let stamp = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        sync.isEnabled = false
        list.ideas = ["Device"]
        list.modifiedDate = Date()
        if completed { storage.saveCompleted(list) } else { storage.saveDraft(list) }
        try replace("1. Original", with: "1. Vault", in: file)
        try FileManager.default.setAttributes([.modificationDate: stamp.addingTimeInterval(1)], ofItemAtPath: file.path)
        sync.isEnabled = true
        sync.importExternalChangesIfNeeded()
        let summaries = await sync.reviewSummaries()
        XCTAssertEqual(summaries.map(\.id), [list.id])
        XCTAssertEqual(summaries.first?.title, prompt.formattedTitle)
        XCTAssertNotNil(summaries.first?.lastSynced)
        XCTAssertEqual(summaries.first?.issue, .divergent)
        let opened = await sync.review(id: list.id)
        let review = try XCTUnwrap(opened)
        XCTAssertEqual(review.local.ideas, ["Device"])
        XCTAssertEqual(review.preview?.ideas, ["Vault"])
        return (review, file)
    }

    func testOfflineConflictAndChoiceSurviveRelaunchWithoutAutomaticReplacement() async throws {
        let (review, file) = try await offlineConflict()
        let id = review.local.id
        sync.select(.vault, for: review)
        _ = await sync.reviewSummaries()
        let next = ObsidianSyncManager(defaults: defaults, localFolder: root)
        next.importExternalChangesIfNeeded()
        let reopened = await next.review(id: id)
        let restored = try XCTUnwrap(reopened)
        XCTAssertEqual(restored.choice, .vault)
        XCTAssertEqual(storage.loadList(id: id)?.ideas, ["Device"])
        let original = try Data(contentsOf: file)
        let result = await next.resolve(restored, keeping: .vault)
        XCTAssertEqual(result, .resolved)
        XCTAssertEqual(storage.loadList(id: id)?.ideas, ["Vault"])
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertNil(defaults.data(forKey: ObsidianSyncManager.reviewsKey))
        XCTAssertNil(defaults.string(forKey: "obsidian_sync_warning"))
    }

    func testNewVaultEditDuringReviewInvalidatesChoiceAndRequiresFreshPreview() async throws {
        let (review, file) = try await offlineConflict()
        sync.select(.local, for: review)
        try replace("1. Vault", with: "1. Newer vault", in: file)
        let stale = await sync.resolve(review, keeping: .local)
        XCTAssertEqual(stale, .changed)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("1. Newer vault"))
        let opened = await sync.review(id: review.local.id)
        let current = try XCTUnwrap(opened)
        XCTAssertNil(current.choice)
        XCTAssertEqual(current.preview?.ideas, ["Newer vault"])
        let applied = await sync.resolve(current, keeping: .local)
        XCTAssertEqual(applied, .resolved)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("1. Device"))
        let retry = await syncNow()
        XCTAssertEqual(retry.conflicts, 0)
    }

    func testNewDeviceEditDuringReviewPreventsStaleImportAndDuplicate() async throws {
        let (review, file) = try await offlineConflict()
        var current = review.local
        current.ideas = ["Newer device"]
        storage.saveDraft(current)
        for choice in ObsidianReview.Choice.allCases {
            let stale = await sync.resolve(review, keeping: choice)
            XCTAssertEqual(stale, .changed)
        }
        XCTAssertEqual(storage.loadDrafts().map(\.ideas), [["Newer device"]])
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("1. Vault"))
    }

    func testSaveBothRetainsCompletionAndCreatesOneDistinctDraft() async throws {
        let (review, _) = try await offlineConflict(completed: true)
        let result = await sync.resolve(review, keeping: .both)
        XCTAssertEqual(result, .resolved)
        let replay = await sync.resolve(review, keeping: .both)
        XCTAssertEqual(replay, .changed)
        let original = try XCTUnwrap(storage.loadList(id: review.local.id))
        XCTAssertTrue(original.isComplete)
        XCTAssertEqual(original.completedAt, review.local.completedAt)
        XCTAssertEqual(original.createdDate, review.local.createdDate)
        XCTAssertEqual(original.prompt, review.local.prompt)
        XCTAssertEqual(original.ideas, ["Vault"])
        let drafts = storage.loadDrafts()
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts.first?.ideas, ["Device"])
        XCTAssertNotEqual(drafts.first?.id, original.id)
        let resultAfterRetry = await syncNow()
        XCTAssertEqual(resultAfterRetry.synced, 2)
        XCTAssertEqual(try files().count, 2)
    }

    func testUnavailableAndMalformedConflictCannotBeOverwrittenDuringForegroundRetry() async throws {
        let (review, file) = try await offlineConflict()
        let original = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        sync.importExternalChangesIfNeeded()
        let missing = await sync.review(id: review.local.id)
        XCTAssertEqual(missing?.issue, .unavailable)
        XCTAssertNil(missing?.preview)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let unavailable = await sync.resolve(review, keeping: .local)
        XCTAssertEqual(unavailable, .unavailable)
        try original.write(to: file)
        try replace("1. Vault", with: "- Unsupported", in: file)
        sync.importExternalChangesIfNeeded()
        let malformed = await sync.review(id: review.local.id)
        XCTAssertEqual(malformed?.issue, .malformed)
        XCTAssertNil(malformed?.preview)
        XCTAssertEqual(storage.loadDrafts().first?.ideas, ["Device"])
        try original.write(to: file)
        sync.importExternalChangesIfNeeded()
        let restored = await sync.review(id: review.local.id)
        XCTAssertEqual(restored?.issue, .divergent)
        XCTAssertEqual(restored?.preview?.ideas, ["Vault"])
    }

    func testRetryAfterRemoteRevertStillRequiresConfirmationUntilIdeasMatch() async throws {
        let (review, file) = try await offlineConflict()
        try replace("1. Vault", with: "1. Original", in: file)
        await sync.retryReview(id: review.local.id)
        let restored = await sync.review(id: review.local.id)
        XCTAssertEqual(restored?.preview?.ideas, ["Original"])
        XCTAssertEqual(storage.loadDrafts().first?.ideas, ["Device"])
        try replace("1. Original", with: "1. Device", in: file)
        await sync.retryReview(id: review.local.id)
        let summaries = await sync.reviewSummaries()
        XCTAssertTrue(summaries.isEmpty)
    }

    func testResolvingOneReviewRetainsOtherIssueAndItsWarning() async throws {
        let (review, firstFile) = try await offlineConflict()
        let other = IdeaList(prompt: Prompt(text: "Another", category: .creative), ideas: ["Second"])
        storage.saveDraft(other)
        _ = await syncNow()
        let file = try XCTUnwrap(files().first { $0.lastPathComponent != firstFile.lastPathComponent })
        try replace("1. Second", with: "- Unsupported", in: file)
        _ = await syncNow()
        let all = await sync.reviewSummaries()
        XCTAssertEqual(Set(all.map(\.id)), [review.local.id, other.id])
        let result = await sync.resolve(review, keeping: .vault)
        XCTAssertEqual(result, .resolved)
        let remaining = await sync.reviewSummaries()
        XCTAssertEqual(remaining.map(\.id), [other.id])
        XCTAssertEqual(remaining.first?.issue, .malformed)
        XCTAssertEqual(defaults.string(forKey: "obsidian_sync_warning"), "1 note needs attention.")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("- Unsupported"))
    }
}
