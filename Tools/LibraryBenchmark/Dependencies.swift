import Foundation

// Only bundled pack enumeration and the vault service are unused in the benchmark.
@MainActor struct PackManager {
    static let shared = PackManager()
    let purchasedPacks: [PromptPack] = []
}

final class ObsidianSyncManager {
    static let shared = ObsidianSyncManager()
    init(defaults: UserDefaults = .standard) {}
    func syncIdeaList(_ list: IdeaList) {}
    func deleteFile(for list: IdeaList) {}
    func cancelPendingWrites() {}
}
