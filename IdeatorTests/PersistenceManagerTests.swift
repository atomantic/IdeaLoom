import XCTest
@testable import Ideator

final class PersistenceManagerTests: XCTestCase {
    private let suite = "PersistenceManagerTests." + UUID().uuidString
    private var defaults: UserDefaults!
    private var manager: PersistenceManager!

    private func openLibrary() -> PersistenceManager {
        PersistenceManager(defaults: defaults, sync: ObsidianSyncManager(defaults: defaults))
    }

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)!
        manager = openLibrary()
    }

    override func tearDown() {
        manager = nil
        let database = LibraryStore(defaults: defaults).url
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: database.path + suffix)
        }
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    // MARK: - Helpers

    private func makePrompt(text: String = "Test prompt") -> Prompt {
        let cat = FlexibleCategory(id: "test", name: "Test", icon: "star", color: "blue", packId: nil, packName: nil)
        return Prompt(text: text, flexibleCategory: cat)
    }

    private func makeIdeaList(promptText: String = "Test prompt", ideas: [String] = ["Idea 1"], isComplete: Bool = false) -> IdeaList {
        let prompt = makePrompt(text: promptText)
        return IdeaList(prompt: prompt, ideas: ideas, isComplete: isComplete)
    }

    func testColdHomeLoadsOnlyMatchingHistoryInStableOrder() throws {
        let daily = makeIdeaList(promptText: "Daily", isComplete: true)
        let other = makeIdeaList(promptText: "Other", isComplete: true)
        let unrelated = makeIdeaList(promptText: "Unrelated", isComplete: true)
        let draft = IdeaList(prompt: daily.prompt, ideas: ["Draft"])
        for list in [other, daily, unrelated] { XCTAssertTrue(manager.saveCompleted(list)) }
        XCTAssertTrue(manager.saveDraft(draft))
        let keys: Set<String> = ["\(daily.id):Idea 1", "\(other.id):Idea 2", "\(draft.id):Draft", "invalid", "\(UUID()):stale"]
        manager.saveStarredIdeaKeys(keys)
        defaults.set(true, forKey: "PromptUsageMigrationCompleted")
        defaults.set(true, forKey: "streak_migration_v1_done")
        let cold = openLibrary()
        try cold.prepareForLaunch()
        XCTAssertEqual(cold.listCount(completed: false), 1)
        XCTAssertEqual(cold.listCount(completed: true), 3)
        let home = cold.homeHistory(promptID: daily.prompt.id)
        XCTAssertEqual(home.lists.map(\.id), [other.id, daily.id])
        XCTAssertEqual(home.stars, keys)
        XCTAssertEqual(BestIdea.collect(from: home.lists, starredKeys: home.stars).map(\.key),
                       BestIdea.collect(from: manager.loadCompleted(), starredKeys: keys).map(\.key))
        manager.saveStarredIdeaKeys([])
        XCTAssertTrue(cold.homeHistory(promptID: nil).lists.isEmpty)
        XCTAssertEqual(cold.homeHistory(promptID: daily.prompt.id).lists.map(\.id), [daily.id])
        XCTAssertTrue(manager.saveCompleted(draft))
        XCTAssertEqual(cold.listCount(completed: false), 0)
        XCTAssertEqual(cold.listCount(completed: true), 4)
        XCTAssertEqual(cold.homeHistory(promptID: daily.prompt.id).lists.map(\.id), [daily.id, draft.id])
    }

    func testColdHomeHandlesMoreStarKeysThanTheSQLiteBindLimit() throws {
        let starred = makeIdeaList(isComplete: true)
        XCTAssertTrue(manager.saveCompleted(starred))
        var keys = Set((0..<1100).map { _ in "\(UUID()):deleted" })
        keys.insert("\(starred.id):Idea 1")
        manager.saveStarredIdeaKeys(keys)
        XCTAssertEqual(openLibrary().homeHistory(promptID: nil).lists.map(\.id), [starred.id])
    }

    // MARK: - Drafts

    func testSaveDraft_loadDrafts_roundTrip() {
        let draft = makeIdeaList(promptText: "Draft prompt", ideas: ["Alpha"])
        manager.saveDraft(draft)

        let loaded = manager.loadDrafts()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].id, draft.id)
        XCTAssertEqual(loaded[0].ideas, ["Alpha"])
    }

    func testDeleteDraft_removesCorrectItem() {
        let draft1 = makeIdeaList(promptText: "First")
        let draft2 = makeIdeaList(promptText: "Second")
        manager.saveDraft(draft1)
        manager.saveDraft(draft2)
        XCTAssertEqual(manager.loadDrafts().count, 2)

        manager.deleteDraft(withId: draft1.id)

        let remaining = manager.loadDrafts()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining[0].id, draft2.id)
    }

    func testGetDraft_returnsMatchingDraft() {
        let prompt = makePrompt(text: "Specific prompt")
        let draft = IdeaList(prompt: prompt, ideas: ["Match me"])
        manager.saveDraft(draft)

        let found = manager.getDraft(for: prompt)
        XCTAssertEqual(found?.id, draft.id)
        XCTAssertEqual(found?.ideas, ["Match me"])
    }

    func testGetDraft_returnsNilWhenNoMatch() {
        let prompt = makePrompt(text: "Missing prompt")
        let result = manager.getDraft(for: prompt)
        XCTAssertNil(result)
    }

    // MARK: - Completed

    func testSaveCompleted_loadCompleted_roundTrip() {
        let list = makeIdeaList(promptText: "Completed prompt", ideas: ["Done"], isComplete: true)
        manager.saveCompleted(list)

        let loaded = manager.loadCompleted()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].id, list.id)
        XCTAssertEqual(loaded[0].isComplete, true)
    }

    func testSaveCompleted_removesDraft() {
        let list = makeIdeaList(promptText: "WIP", ideas: ["Draft idea"])
        manager.saveDraft(list)
        XCTAssertEqual(manager.loadDrafts().count, 1)

        var completed = list
        completed.isComplete = true
        manager.saveCompleted(completed)

        XCTAssertEqual(manager.loadDrafts().count, 0)
        XCTAssertEqual(manager.loadCompleted().count, 1)
    }

    func testDeleteCompleted_removesCorrectItem() {
        let list1 = makeIdeaList(promptText: "First done")
        let list2 = makeIdeaList(promptText: "Second done")
        manager.saveCompleted(list1)
        manager.saveCompleted(list2)
        XCTAssertEqual(manager.loadCompleted().count, 2)

        manager.deleteCompleted(withId: list1.id)

        let remaining = manager.loadCompleted()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining[0].id, list2.id)
    }

    // MARK: - Custom Prompts

    func testSaveCustomPrompt_deduplicatesByText() {
        let prompt = makePrompt(text: "Unique idea")
        manager.saveCustomPrompt(prompt)
        manager.saveCustomPrompt(prompt)

        let loaded = manager.loadCustomPrompts()
        XCTAssertEqual(loaded.count, 1)
    }

    func testSaveCustomPrompt_allowsDifferentText() {
        let prompt1 = makePrompt(text: "Idea A")
        let prompt2 = makePrompt(text: "Idea B")
        manager.saveCustomPrompt(prompt1)
        manager.saveCustomPrompt(prompt2)

        let loaded = manager.loadCustomPrompts()
        XCTAssertEqual(loaded.count, 2)
    }

    // MARK: - Imported Vault Changes

    func testApplyImportedIdeas_updatesDraftAndCompleted() {
        let draft = makeIdeaList(promptText: "Draft prompt", ideas: ["Old draft"])
        let completed = makeIdeaList(promptText: "Completed prompt", ideas: ["Old done"], isComplete: true)
        manager.saveDraft(draft)
        manager.saveCompleted(completed)

        manager.applyImportedIdeas([
            draft.id: ["New draft idea"],
            completed.id: ["New done idea"]
        ])

        XCTAssertEqual(manager.loadDrafts().first { $0.id == draft.id }?.ideas, ["New draft idea"])
        XCTAssertEqual(manager.loadCompleted().first { $0.id == completed.id }?.ideas, ["New done idea"])
    }

    func testApplyImportedIdeas_ignoresUnknownIds() {
        let draft = makeIdeaList(promptText: "Draft prompt", ideas: ["Kept"])
        manager.saveDraft(draft)

        manager.applyImportedIdeas([UUID(): ["Orphan"]])

        let drafts = manager.loadDrafts()
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts.first?.ideas, ["Kept"])
    }

    func testApplyImportedIdeas_postsNotificationOnlyWhenChanged() {
        let draft = makeIdeaList(promptText: "Draft prompt", ideas: ["Old"])
        manager.saveDraft(draft)

        let posted = expectation(forNotification: .externalIdeasImported, object: nil)
        manager.applyImportedIdeas([draft.id: ["New"]])
        wait(for: [posted], timeout: 1)

        let unexpected = expectation(forNotification: .externalIdeasImported, object: nil)
        unexpected.isInverted = true
        manager.applyImportedIdeas([:])
        wait(for: [unexpected], timeout: 0.2)
    }

    func testCompletionDaySurvivesLocalEditsAndVaultImportsForLegacyLists() throws {
        let date = Date(timeIntervalSince1970: 123456)
        var list = IdeaList(prompt: makePrompt(), ideas: ["Old"], modifiedDate: date, isComplete: true)
        let legacy = try JSONEncoder().encode([list])
        defaults.set(legacy, forKey: "ideator_completed")
        manager.applyImportedIdeas([list.id: ["From vault"]])
        let imported = try XCTUnwrap(manager.loadCompleted().first)
        XCTAssertEqual(imported.completionDate, date)
        XCTAssertGreaterThan(imported.modifiedDate, date)
        list.ideas = ["Edited"]
        list.modifiedDate = Date()
        manager.saveCompleted(list)
        XCTAssertEqual(manager.loadCompleted().first?.completionDate, date)
    }

    // MARK: - Incremental storage and migration

    func testLegacyFixtureMigratesOnceIncludingMetadataAndStableVaultID() throws {
        // Frozen pre-completedAt payload, independent of the current encoder.
        let raw = Data("""
            [{
                "id":"00000000-0000-0000-0000-000000000009",
                "prompt":{
                    "id":"00000000-0000-0000-0000-000000000008",
                    "text":"Gardens", "category":"Creative", "suggestedCount":3,
                    "flexibleCategory":{"id":"creative","name":"Creative","icon":"leaf","color":"green"}
                },
                "ideas":["🌱","line one\\nline two"],"createdDate":42,"modifiedDate":84,"isComplete":false
            }]
            """.utf8)
        let done = makeIdeaList(isComplete: true)
        let custom = makePrompt(text: "Plans")
        let star = "\(done.id.uuidString):0"
        defaults.set(raw, forKey: "ideator_drafts")
        defaults.set(try JSONEncoder().encode([done]), forKey: "ideator_completed")
        defaults.set(try JSONEncoder().encode([custom]), forKey: "custom_prompts")
        defaults.set(try JSONEncoder().encode([custom.id]), forKey: "favorite_prompt_ids")
        defaults.set(try JSONEncoder().encode([star]), forKey: "starred_idea_keys")

        let snapshot = try manager.librarySnapshot()
        let draft = try XCTUnwrap(snapshot.drafts.first)
        XCTAssertEqual(draft.id.uuidString, "00000000-0000-0000-0000-000000000009")
        XCTAssertEqual(draft.ideas, ["🌱", "line one\nline two"])
        XCTAssertEqual(draft.createdDate.timeIntervalSinceReferenceDate, 42)
        XCTAssertEqual(draft.modifiedDate.timeIntervalSinceReferenceDate, 84)
        XCTAssertEqual(snapshot.completed.map(\.id), [done.id])
        XCTAssertEqual(snapshot.customPrompts, [custom])
        XCTAssertEqual(snapshot.favoritePromptIds, [custom.id])
        XCTAssertEqual(snapshot.starredIdeaKeys, [star])

        XCTAssertTrue(manager.saveCompleted(draft))
        XCTAssertEqual(defaults.data(forKey: "ideator_drafts"), raw)
        // Simulate a crash after SQL commit, before persisting the defaults flag.
        defaults.removeObject(forKey: "idea_library_sqlite_v1")
        manager = openLibrary()
        XCTAssertTrue(manager.loadDrafts().isEmpty)
        XCTAssertEqual(Set(manager.loadCompleted().map(\.id)), [draft.id, done.id])
        manager.deleteCompleted(withId: draft.id)
        XCTAssertNil(openLibrary().loadList(id: draft.id))
        XCTAssertTrue(manager.clearAll())
        for key in LibraryStore.Key.legacy { XCTAssertNil(defaults.object(forKey: key.rawValue)) }
        XCTAssertTrue(try openLibrary().librarySnapshot().completed.isEmpty)
    }

    func testDamagedLegacyDataCannotBeOverwrittenAndCanBeRetried() throws {
        let draft = makeIdeaList()
        let raw = try JSONEncoder().encode([draft])
        let damaged = Data("[{".utf8)
        defaults.set(raw, forKey: "ideator_drafts")
        defaults.set(damaged, forKey: "ideator_completed")
        XCTAssertThrowsError(try manager.prepareForLaunch())
        XCTAssertThrowsError(try manager.librarySnapshot())
        XCTAssertFalse(manager.saveDraft(makeIdeaList()))
        XCTAssertFalse(manager.clearAll())
        XCTAssertEqual(defaults.data(forKey: "ideator_drafts"), raw)
        XCTAssertEqual(defaults.data(forKey: "ideator_completed"), damaged)
        defaults.set(Data("[]".utf8), forKey: "ideator_completed")
        XCTAssertEqual(try openLibrary().librarySnapshot().drafts.map(\.id), [draft.id])
    }

    func testInterruptedLegacyCompletionRollsBackOnConflictAndDeduplicatesIdenticalRows() throws {
        let draft = makeIdeaList()
        var completed = draft
        completed.isComplete = true
        completed.ideas = ["Conflicting edit"]
        defaults.set(try JSONEncoder().encode([draft]), forKey: "ideator_drafts")
        defaults.set(try JSONEncoder().encode([completed]), forKey: "ideator_completed")
        XCTAssertThrowsError(try manager.librarySnapshot())
        completed.ideas = draft.ideas
        defaults.set(try JSONEncoder().encode([completed]), forKey: "ideator_completed")
        let restored = try manager.librarySnapshot()
        XCTAssertTrue(restored.drafts.isEmpty)
        XCTAssertEqual(restored.completed.map(\.id), [draft.id])
    }

    func testMissingDatabaseDoesNotReplayFrozenBackup() throws {
        let draft = makeIdeaList()
        defaults.set(try JSONEncoder().encode([draft]), forKey: "ideator_drafts")
        XCTAssertTrue(manager.isLibraryAvailable)
        manager.deleteDraft(withId: draft.id)
        manager = nil
        try FileManager.default.removeItem(at: LibraryStore(defaults: defaults).url)
        XCTAssertThrowsError(try openLibrary().librarySnapshot())
    }

    func testTwoConnectionsInvalidateCachedReadsAndRejectStaleOrPartialCloudBatches() throws {
        let draft = makeIdeaList()
        XCTAssertTrue(manager.saveDraft(draft))
        let (before, oldRevision) = try manager.versionedSnapshot()
        XCTAssertEqual(before.drafts.count, 1)
        XCTAssertTrue(openLibrary().saveCompleted(draft))
        XCTAssertFalse(try manager.applyCloudChanges(upserting: [], deleting: [draft.id], customPrompts: [],
                                                      favoritePromptIds: [], starredIdeaKeys: [], expecting: oldRevision))
        let (after, newRevision) = try manager.versionedSnapshot()
        XCTAssertNotEqual(oldRevision, newRevision)
        XCTAssertTrue(after.drafts.isEmpty)
        XCTAssertEqual(after.completed.map(\.id), [draft.id])

        XCTAssertThrowsError(try manager.applyCloudChanges(upserting: [draft], deleting: [draft.id],
                                                            customPrompts: [], favoritePromptIds: [], starredIdeaKeys: []))
        XCTAssertEqual(manager.loadCompleted().count, 1)
        let unexpected = expectation(forNotification: .libraryDidChange, object: nil)
        unexpected.isInverted = true
        XCTAssertTrue(try manager.applyCloudChanges(upserting: [draft], deleting: [], customPrompts: [draft.prompt],
                                                     favoritePromptIds: [draft.prompt.id], starredIdeaKeys: [],
                                                     expecting: newRevision))
        XCTAssertTrue(manager.loadCompleted().isEmpty)
        XCTAssertEqual(manager.loadDrafts().map(\.id), [draft.id])
        XCTAssertEqual(openLibrary().loadFavoritePromptIds(), [draft.prompt.id])
        wait(for: [unexpected], timeout: 0.1)
    }

    func testCloudCheckpointIsAtomicAndResetPreservesMonotonicRevision() throws {
        let old = Data([1, 2, 3])
        let new = Data([4, 5, 6])
        let list = makeIdeaList()
        let removedID = UUID()
        try manager.saveCloudCheckpoint(old)
        let (_, revision) = try manager.versionedSnapshot()
        XCTAssertFalse(try manager.applyCloudChanges(upserting: [list], deleting: [], customPrompts: [],
                                                      favoritePromptIds: [], starredIdeaKeys: [],
                                                      expecting: revision - 1, checkpoint: new))
        XCTAssertEqual(try openLibrary().cloudCheckpoint(), old)
        let notification = expectation(forNotification: .externalIdeasImported, object: nil) { note in
            note.object as? Set<UUID> == [list.id, removedID]
        }
        XCTAssertTrue(try manager.applyCloudChanges(upserting: [list], deleting: [removedID], customPrompts: [],
                                                     favoritePromptIds: [], starredIdeaKeys: [],
                                                     expecting: revision, checkpoint: new))
        wait(for: [notification], timeout: 1)
        XCTAssertEqual(try openLibrary().cloudCheckpoint(), new)
        let (_, afterApply) = try manager.versionedSnapshot()
        XCTAssertGreaterThan(afterApply, revision)
        XCTAssertTrue(manager.clearAll())
        XCTAssertNil(try openLibrary().cloudCheckpoint())
        XCTAssertGreaterThan(try openLibrary().versionedSnapshot().1, afterApply)
    }

    func testWarmReadsMatchReopenedOrderAcrossTransitionsAndEdits() throws {
        XCTAssertTrue(try manager.librarySnapshot().drafts.isEmpty)
        let first = makeIdeaList()
        var second = makeIdeaList()
        XCTAssertTrue(manager.saveDraft(first))
        XCTAssertTrue(manager.saveDraft(second))
        second.ideas = ["Edited"]
        XCTAssertTrue(manager.saveDraft(second))
        XCTAssertEqual(manager.loadDrafts().last?.ideas, second.ideas)
        XCTAssertTrue(manager.saveCompleted(second))
        XCTAssertTrue(manager.saveCompleted(first))
        XCTAssertFalse(manager.saveDraft(first))
        let fresh = try openLibrary().librarySnapshot()
        XCTAssertTrue(fresh.drafts.isEmpty)
        XCTAssertTrue(manager.loadDrafts().isEmpty)
        XCTAssertEqual(fresh.completed.map(\.id), [second.id, first.id])
        XCTAssertEqual(manager.loadCompleted().map(\.id), fresh.completed.map(\.id))
    }

    func testConcurrentConnectionsPreserveIndependentEdits() throws {
        let writers = [manager!, openLibrary(), openLibrary()]
        let lists = (0..<30).map { makeIdeaList(promptText: "Draft \($0)") }
        let delivered = expectation(forNotification: .libraryDidChange, object: nil) { _ in
            Thread.isMainThread
        }
        delivered.expectedFulfillmentCount = lists.count
        DispatchQueue.concurrentPerform(iterations: writers.count) { writer in
            for index in stride(from: writer, to: lists.count, by: writers.count) {
                XCTAssertTrue(writers[writer].saveDraft(lists[index]))
            }
        }
        wait(for: [delivered], timeout: 2)
        for reader in writers {
            XCTAssertEqual(Set(reader.loadDrafts().map(\.id)), Set(lists.map(\.id)))
            XCTAssertEqual(try reader.versionedSnapshot().1, Int64(lists.count))
        }
    }

    func testKeyedReadsAndAtomicConflictCopyFailure() throws {
        let lists = (0..<403).map { makeIdeaList(promptText: "Draft \($0)") }
        let selected = Set(lists.dropLast().map(\.id))
        defaults.set(try JSONEncoder().encode(lists), forKey: "ideator_drafts")
        XCTAssertEqual(Set(manager.loadLists(ids: selected).map(\.id)), selected)
        XCTAssertTrue(manager.loadLists(ids: []).isEmpty)
        let draft = lists[0]
        XCTAssertTrue(manager.applyImportedIdeas([draft.id: ["Edited"]], savingCopy: lists[1]).isEmpty)
        XCTAssertEqual(manager.loadList(id: draft.id)?.ideas, draft.ideas)
        let copy = makeIdeaList()
        XCTAssertEqual(manager.applyImportedIdeas([draft.id: ["Edited"]], savingCopy: copy), [draft.id])
        XCTAssertEqual(openLibrary().loadList(id: draft.id)?.ideas, ["Edited"])
        XCTAssertNotNil(openLibrary().loadList(id: copy.id))
    }

    // MARK: - clearAll

    func testClearAll_removesEverything() {
        manager.saveDraft(makeIdeaList(promptText: "Draft"))
        manager.saveCompleted(makeIdeaList(promptText: "Completed"))
        manager.saveCustomPrompt(makePrompt(text: "Custom"))

        manager.clearAll()

        XCTAssertEqual(manager.loadDrafts().count, 0)
        XCTAssertEqual(manager.loadCompleted().count, 0)
        XCTAssertEqual(manager.loadCustomPrompts().count, 0)
    }
}
