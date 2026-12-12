import Foundation

/// Only debug launches can select an isolated UI test library.
/// Reusing the UUID intentionally reopens the same library after relaunch.
enum AppEnvironment {
    static let uiTestID: UUID? = {
        #if DEBUG
        if let id = ProcessInfo.processInfo.environment["IDEALOOM_UI_TEST_ID"] {
            return UUID(uuidString: id)
        }
        #endif
        return nil
    }()

    #if DEBUG
    /// Seed only the disposable suite, before any timed launches. This also
    /// lets a signed UI test run on a device without touching its real library.
    static func seedLaunchFixture() throws {
        guard uiTestID != nil, UserDefaults.app !== UserDefaults.standard,
              let size = ProcessInfo.processInfo.environment["IDEALOOM_FIXTURE_SIZE"].flatMap(Int.init),
              [100, 1000, 10000].contains(size) else { return }
        let prompts = (0..<100).map { Prompt(text: "Topic \($0)", category: .creative) }
        let lists = (0..<size).map { index in
            let complete = index >= size / 2
            let date = Date(timeIntervalSince1970: Double(1_700_000_000 + index))
            return IdeaList(prompt: prompts[index % prompts.count],
                            ideas: (1...(complete ? 10 : 4)).map { "Fixture \(index) idea \($0)" },
                            createdDate: date, modifiedDate: date, isComplete: complete)
        }
        try PersistenceManager.shared.applyCloudChanges(upserting: lists, deleting: [],
                                                       customPrompts: [], favoritePromptIds: [], starredIdeaKeys: [])
    }
    #endif

    static let testVault: URL? = {
        #if DEBUG && targetEnvironment(simulator)
        guard let id = uiTestID, ProcessInfo.processInfo.environment["IDEALOOM_BLOCKED_VAULT"] == "1" else { return nil }
        // A regular file at the destination makes directory creation fail,
        // even on a simulator with no iCloud account or Files provider.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("Idea Loom"))
            return folder
        } catch {
            preconditionFailure("Cannot prepare UI test vault: \(error)")
        }
        #else
        return nil
        #endif
    }()
}

extension UserDefaults {
    static let app: UserDefaults = {
        guard let id = AppEnvironment.uiTestID else { return .standard }
        guard let isolated = UserDefaults(suiteName: "net.shadowpuppet.ideator.ui-tests.\(id.uuidString)") else {
            preconditionFailure("UI test library unavailable")
        }
        isolated.register(defaults: [
            "hasCompletedOnboarding": true,
            "defaultListSize": 2,
            "obsidian_sync_enabled": AppEnvironment.testVault != nil
        ])
        return isolated
    }()
}

#if DEBUG && targetEnvironment(simulator)
extension Notification.Name {
    static let testWidgetURL = Notification.Name("testWidgetURL")
}
#endif
