import Foundation
import CryptoKit

enum CloudFailure: Error {
    case signedOut, unbound, accountChanged, invalidRecord, stale, unavailable
}

enum CloudItem: Codable {
    case list(IdeaList), prompt(Prompt), favorite(UUID), star(String), deleted(String)

    var key: String {
        switch self {
        case .list(let list): return "list-" + list.id.uuidString
        case .prompt(let prompt): return "prompt-" + prompt.id.uuidString
        case .favorite(let id): return "favorite-" + id.uuidString
        case .star(let key): return "star-" + key.uuidFromString()
        case .deleted(let key): return key
        }
    }

    static func decode(_ data: Data, key: String) throws -> CloudItem {
        let item = try JSONDecoder().decode(CloudItem.self, from: data)
        guard item.key == key, let prefix = key.split(separator: "-").first,
              ["list", "prompt", "favorite", "star"].contains(String(prefix)),
              UUID(uuidString: String(key.dropFirst(prefix.count + 1))) != nil
        else { throw CloudFailure.invalidRecord }
        return item
    }

    // An empty digest means a known tombstone. A missing digest means never seen.
    static func digest(_ data: Data, key: String) throws -> Data {
        if case .deleted = try decode(data, key: key) { return Data() }
        return Data(SHA256.hash(data: data))
    }
}

struct CloudMerge {
    var server: [String: Data]
    var uploads: [String: Data] = [:]
    var upserts: [IdeaList] = []
    var removals: [IdeaList] = []
    var prompts: [Prompt]
    var favorites: Set<UUID>
    var stars: Set<String>
    var changed = false

    init(local: LibrarySnapshot, base: [String: Data], incoming: [String: Data]) throws {
        server = base
        prompts = local.customPrompts
        favorites = local.favoritePromptIds
        stars = local.starredIdeaKeys
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var items: [String: CloudItem] = [:]
        for list in local.completed + local.drafts { items[CloudItem.list(list).key] = .list(list) }
        for prompt in prompts { items[CloudItem.prompt(prompt).key] = .prompt(prompt) }
        for id in favorites { items[CloudItem.favorite(id).key] = .favorite(id) }
        for star in stars { items[CloudItem.star(star).key] = .star(star) }

        for (key, data) in incoming {
            server[key] = try CloudItem.digest(data, key: key)
        }
        for key in Set(server.keys).union(items.keys) {
            let item = items[key] ?? .deleted(key)
            let data = try encoder.encode(item)
            let digest = items[key] == nil ? Data() : Data(SHA256.hash(data: data))
            let previous = base[key]
            guard server[key] != digest else { continue }
            if server[key] == previous {
                // Never revive a removed list by saving from an old editor.
                if previous == Data(), case .list(let list) = item {
                    removals.append(list)
                    changed = true
                } else {
                    uploads[key] = data
                }
                continue
            }
            guard let bytes = incoming[key] else { throw CloudFailure.invalidRecord }
            let other = try CloudItem.decode(bytes, key: key)
            if digest != (previous ?? Data()) {
                if case .deleted = item {
                    uploads[key] = data
                    continue
                }
                if case .list(let mine) = item, case .list(let theirs) = other,
                   mine.ideas != theirs.ideas || mine.isComplete != theirs.isComplete {
                    let copyID = (key + digest.base64EncodedString()).uuidFromString()
                    guard let id = UUID(uuidString: copyID) else { throw CloudFailure.invalidRecord }
                    let copy = IdeaList(id: id, prompt: mine.prompt, ideas: mine.ideas,
                                        createdDate: mine.createdDate, modifiedDate: mine.modifiedDate)
                    let draft = CloudItem.list(copy)
                    if items[draft.key] == nil, server[draft.key] == nil {
                        upserts.append(copy)
                        uploads[draft.key] = try encoder.encode(draft)
                    }
                }
            }
            changed = true
            switch other {
            case .list(let list): upserts.append(list)
            case .prompt(let prompt):
                prompts.removeAll { $0.id == prompt.id }
                prompts.append(prompt)
            case .favorite(let id): favorites.insert(id)
            case .star(let star): stars.insert(star)
            case .deleted:
                switch item {
                case .list(let list): removals.append(list)
                case .prompt(let prompt): prompts.removeAll { $0.id == prompt.id }
                case .favorite(let id): favorites.remove(id)
                case .star(let star): stars.remove(star)
                case .deleted: break
                }
            }
        }
    }
}
