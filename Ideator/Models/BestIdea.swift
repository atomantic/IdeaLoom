import Foundation

/// A star is identified by its list ID and trimmed text. An edit or deletion can
/// leave a stored key without a matching idea, so only display and count matches.
struct BestIdea {
    let key: String
    let ideaText: String
    let prompt: Prompt

    static func collect(from completed: [IdeaList], starredKeys: Set<String>) -> [BestIdea] {
        var remaining = starredKeys
        var results: [BestIdea] = []
        for list in completed where list.isComplete {
            if remaining.isEmpty { break }
            let prefix = list.id.uuidString + ":"
            for idea in list.ideas {
                let text = idea.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, let key = remaining.remove(prefix + text) else { continue }
                results.append(BestIdea(key: key, ideaText: text, prompt: list.prompt))
            }
        }
        return results
    }
}
