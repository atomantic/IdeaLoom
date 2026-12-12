import Darwin
import Foundation

// Build identical libraries in fresh processes so getrusage peak RSS is comparable.
let args = CommandLine.arguments
let count = Int(args[2])!
let samples = 21
let suite = "net.shadowpuppet.ideator.benchmark." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
let isLegacy = args[1] == "defaults"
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
    for (key, complete) in [(draftKey, false), (historyKey, true)] {
        let lists = (0..<(count / 2)).map { index -> IdeaList in
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + (complete ? count : 0)))!
            let date = Date(timeIntervalSince1970: Double(1_700_000_000 + index))
            let ideas = (1...(complete ? 10 : 4)).map { "Public park \(index) idea \($0)" }
            return IdeaList(id: id, prompt: prompt, ideas: ideas, createdDate: date, modifiedDate: date, isComplete: complete)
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

try seed()
var manager: PersistenceManager! = PersistenceManager(defaults: defaults)
defer { manager = nil }
let drafts = isLegacy ? try read(draftKey) : manager.loadDrafts()
// Home loads completed lists on appearance, before the first editing session.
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
let results = [edits, completions, history].map { measurements in
    let times = measurements.sorted()
    return String(format: "%.3f / %.3f", times[samples / 2], times[Int(ceil(Double(samples) * 0.95)) - 1])
}
print("| \(count) | \(args[1]) | \(results.joined(separator: " | ")) | \(String(format: "%.3f", reopened)) | \(String(format: "%.1f", Double(usage.ru_maxrss) / 1_048_576)) |")
