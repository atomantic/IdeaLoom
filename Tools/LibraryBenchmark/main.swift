import Darwin
import Foundation

// Build identical libraries in fresh processes so getrusage peak RSS is comparable.
let args = CommandLine.arguments
let count = Int(args[2])!
let samples = 21
let suite = "net.shadowpuppet.ideator.benchmark." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
let isLegacy = args[1] == "defaults"
let cold = ["snapshot", "home"].contains(args[1])
let draftKey = "ideator_drafts"
let historyKey = "ideator_completed"
let databaseURL = LibraryStore(defaults: defaults).url
defer {
    defaults.removePersistentDomain(forName: suite)
    for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: databaseURL.path + suffix)
    }
}

func seed() throws {
    let prompt = Prompt(text: "Ways to design a city", category: .creative)
    let topics = (0..<100).map { Prompt(text: "Topic \($0)", category: .creative) }
    for (key, complete) in [(draftKey, false), (historyKey, true)] {
        let lists = (0..<(count / 2)).map { index -> IdeaList in
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + (complete ? count : 0)))!
            let date = Date(timeIntervalSince1970: Double(1_700_000_000 + index))
            let ideas = (1...(complete ? 10 : 4)).map { "Public park \(index) idea \($0)" }
            return IdeaList(id: id, prompt: cold ? topics[index % topics.count] : prompt, ideas: ideas, createdDate: date, modifiedDate: date, isComplete: complete)
        }
        defaults.set(try JSONEncoder().encode(lists), forKey: key)
    }
}

func read(_ key: String) throws -> [IdeaList] {
    try JSONDecoder().decode([IdeaList].self, from: defaults.data(forKey: key)!)
}

func measure(_ action: (Int) throws -> Void) rethrows -> [Double] {
    try (0..<samples).map { index in
        let start = DispatchTime.now().uptimeNanoseconds
        try autoreleasepool { try action(index) }
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }
}

func stats(_ measurements: [Double]) -> String {
    let times = measurements.sorted()
    return String(format: "%.3f / %.3f", times[samples / 2], times[Int(ceil(Double(samples) * 0.95)) - 1])
}

func coldReads() throws {
    let daily = Prompt(text: "Topic 0", category: .creative)
    let starred = try read(historyKey)[1]
    let star = starred.id.uuidString + ":" + starred.ideas[0]
    defaults.set(try JSONEncoder().encode([star]), forKey: "starred_idea_keys")
    defaults.set(true, forKey: "PromptUsageMigrationCompleted")
    defaults.set(true, forKey: "streak_migration_v1_done")
    let start = DispatchTime.now().uptimeNanoseconds
    try PersistenceManager(defaults: defaults).prepareForLaunch()
    let migration = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    let times = try measure { _ in
        let library = PersistenceManager(defaults: defaults)
        let history: [IdeaList]
        let keys: Set<String>
        if args[1] == "snapshot" {
            let snapshot = try library.librarySnapshot()
            precondition(snapshot.drafts.count == count / 2)
            history = snapshot.completed
            keys = snapshot.starredIdeaKeys
        } else {
            try library.prepareForLaunch()
            precondition(library.listCount(completed: false) == count / 2)
            (history, keys) = library.homeHistory(promptID: daily.id)
        }
        precondition(history.contains { $0.prompt.id == daily.id })
        precondition(BestIdea.collect(from: history, starredKeys: keys).map(\.key) == [star])
    }
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print("| \(count) | \(args[1]) | \(stats(times)) | \(String(format: "%.2f", migration)) | \(String(format: "%.1f", Double(usage.ru_maxrss) / 1_048_576)) |")
}

try seed()
if cold {
    try coldReads()
} else {
    var manager: PersistenceManager! = PersistenceManager(defaults: defaults)
    defer { manager = nil }
    let drafts = isLegacy ? try read(draftKey) : manager.loadDrafts()
    // Warm both stores for the editing and repeat History comparisons.
    let homeCount = isLegacy ? try read(historyKey).count : manager.loadCompleted().count
    precondition(drafts.count == count / 2 && homeCount == count / 2)
    let edits = try measure { i in
        var list = drafts[i]
        list.ideas.append("Extra idea")
        if isLegacy {
            var all = try read(draftKey)
            all[all.firstIndex(where: { $0.id == list.id })!] = list
            defaults.set(try JSONEncoder().encode(all), forKey: draftKey)
        } else {
            precondition(manager.saveDraft(list))
        }
    }
    let completions = try measure { i in
        var list = drafts[i]
        list.ideas.append(contentsOf: Array(repeating: "Finished", count: 6))
        list.isComplete = true
        if isLegacy {
            var all = try read(historyKey)
            all.append(list)
            defaults.set(try JSONEncoder().encode(all), forKey: historyKey)
            var remaining = try read(draftKey)
            remaining.removeAll { $0.id == list.id }
            defaults.set(try JSONEncoder().encode(remaining), forKey: draftKey)
            // Before incremental storage, deleting a draft re-read history to
            // guard against removing a completed mirror.
            let reread = try read(historyKey)
            precondition(reread.contains { $0.id == list.id })
        } else {
            precondition(manager.saveCompleted(list))
        }
    }
    func openHistory(_ library: PersistenceManager) throws {
        let lists = isLegacy ? try read(historyKey) : library.loadCompleted()
        let sorted = lists.sorted { $0.completionDate > $1.completionDate }
        precondition(sorted.count == count / 2 + samples)
    }
    let history = try measure { _ in try openHistory(manager) }
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    // Separately measure first History access without a decoded list cache.
    let start = DispatchTime.now().uptimeNanoseconds
    try openHistory(PersistenceManager(defaults: defaults))
    let reopened = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    let results = [edits, completions, history].map(stats)
    print("| \(count) | \(args[1]) | \(results.joined(separator: " | ")) | \(String(format: "%.3f", reopened)) | \(String(format: "%.1f", Double(usage.ru_maxrss) / 1_048_576)) |")
}
