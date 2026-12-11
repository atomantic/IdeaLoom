import Foundation
import CryptoKit
import os.log

/// One instance per batch, confined to the sync queue.
struct VaultMirror {
    /// Formatters are expensive to build and thread-safe to format with.
    private static let fileDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
    private static let isoFormatter = ISO8601DateFormatter()

    struct Revision: Codable {
        let name: String
        let digest: Data
        let ideas: Data
        let header: Data
        let modified: Date?
    }

    enum Outcome {
        case saved(Revision)
        case imported([String], Revision)
        case unchanged
    }

    enum Failure: Error { case conflict, inaccessible }

    let folder: URL
    let legacyWrites: [String: Double]

    private func digest(_ text: String) -> Data {
        Data(SHA256.hash(data: Data(text.utf8)))
    }

    private func ideasDigest(_ ideas: [String]) throws -> Data {
        Data(SHA256.hash(data: try JSONEncoder().encode(ideas)))
    }

    /// Prefer existing titles and links. A second list for the same prompt
    /// uses a stable UUID suffix instead of replacing the first list.
    private func destination(_ list: IdeaList, revision: Revision?) -> URL {
        if let revision { return folder.appendingPathComponent(revision.name) }
        let title = folder.appendingPathComponent(fileName(for: list, unique: false))
        let unique = folder.appendingPathComponent(fileName(for: list, unique: true))
        if FileManager.default.fileExists(atPath: unique.path) { return unique }
        if FileManager.default.fileExists(atPath: title.path),
           let content = try? String(contentsOf: title, encoding: .utf8),
           parseMarkdown(content)?.id != list.id { return unique }
        return title
    }

    private func modificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Coordinate the comparison and replacement together so a file provider
    /// cannot install an unseen version in between them.
    func reconcile(_ list: IdeaList, revision: Revision?, exporting: Bool) throws -> Outcome {
        let url = destination(list, revision: revision)
        if !exporting {
            guard FileManager.default.fileExists(atPath: url.path) else { return .unchanged }
            if let date = revision?.modified, modificationDate(url) == date { return .unchanged }
        }

        var error: NSError?
        var result: Result<Outcome, Error>?
        let access: (URL) -> Void = { file in
            result = Result { try reconcileFile(file, list: list, revision: revision, exporting: exporting) }
        }
        let coordinator = NSFileCoordinator()
        if exporting {
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &error, byAccessor: access)
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &error, byAccessor: access)
        }
        if let error { throw error }
        guard let result else { throw Failure.inaccessible }
        return try result.get()
    }

    private func reconcileFile(_ file: URL, list: IdeaList, revision: Revision?, exporting: Bool) throws -> Outcome {
        let name = file.lastPathComponent
        let local = try ideasDigest(list.ideas)
        if FileManager.default.fileExists(atPath: file.path) {
            let content = try String(contentsOf: file, encoding: .utf8)
            let hash = digest(content)
            if hash != revision?.digest {
                guard let note = parseMarkdown(content), note.id == list.id else {
                    Logger().warning("Vault conflict: invalid Markdown or unexpected list ID")
                    throw Failure.conflict
                }
                let stamp = legacyWrites[name]
                let date = modificationDate(file)
                let legacyUnchanged = revision == nil && stamp != nil && date?.timeIntervalSince1970 == stamp
                if !legacyUnchanged {
                    // User-authored frontmatter and headings are outside the numbered
                    // list contract. Never acknowledge them as safe to overwrite.
                    let header = headerDigest(content)
                    if let revision {
                        guard header == revision.header else {
                            Logger().warning("Vault conflict: frontmatter or heading changed")
                            throw Failure.conflict
                        }
                    } else if stamp == nil {
                        guard header == headerDigest(formatMarkdown(list)) else { throw Failure.conflict }
                    }
                    let current = Revision(name: name, digest: hash, ideas: try ideasDigest(note.ideas), header: header, modified: date)
                    if note.ideas == list.ideas { return .saved(current) }
                    // Only accept an external edit if local content still matches
                    // the last shared revision. Never guess a winner from clock order.
                    let legacyClean = revision == nil && stamp.map { list.modifiedDate.timeIntervalSince1970 <= $0 } == true
                    guard local == revision?.ideas || legacyClean else {
                        Logger().warning("Vault conflict: local and remote ideas diverged")
                        throw Failure.conflict
                    }
                    return .imported(note.ideas, current)
                }
            }
        }

        guard exporting else { return .unchanged }
        let markdown = formatMarkdown(list)
        let hash = digest(markdown)
        if hash != revision?.digest || !FileManager.default.fileExists(atPath: file.path) {
            try markdown.write(to: file, atomically: true, encoding: .utf8)
        }
        return .saved(Revision(name: name, digest: hash, ideas: local, header: headerDigest(markdown), modified: modificationDate(file)))
    }

    /// Only delete a tracked, unchanged mirror, never an entire user folder.
    func remove(_ revision: Revision) throws {
        let url = folder.appendingPathComponent(revision.name)
        var error: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { file in
            result = Result {
                let text = try String(contentsOf: file, encoding: .utf8)
                guard digest(text) == revision.digest else { throw Failure.conflict }
                try FileManager.default.removeItem(at: file)
            }
        }
        if let error { throw error }
        guard let result else { throw Failure.inaccessible }
        try result.get()
    }

    // MARK: - Markdown Parsing

    private func headerDigest(_ content: String) -> Data {
        let lines = content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let header = lines.prefix { $0 != "*No ideas yet*" && $0.firstMatch(of: /^\d+\.\s+/) == nil }
        return digest(header.joined(separator: "\n"))
    }

    private struct ImportedIdeaList {
        let id: UUID
        let ideas: [String]
    }

    private func parseMarkdown(_ content: String) -> ImportedIdeaList? {
        let lines = content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.indices.dropFirst().first(where: { lines[$0] == "---" }),
              let field = lines[1..<end].first(where: { $0.hasPrefix("id: ") }),
              let id = UUID(uuidString: String(field.dropFirst(4))) else { return nil }

        var ideas: [String] = []
        let pattern = /^\d+\.\s+(.+)$/
        for line in lines.dropFirst(end + 1) {
            if let match = line.firstMatch(of: pattern) {
                let text = String(match.1).trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { return nil }
                ideas.append(text)
            } else if line.hasPrefix("    "), !ideas.isEmpty {
                ideas[ideas.count - 1] += "\n" + line.dropFirst(4)
            } else if !line.isEmpty && (!ideas.isEmpty || (!line.hasPrefix("# ") && !line.hasPrefix("> ") && line != "*No ideas yet*")) {
                // Unsupported structures must never turn a partial read into a destructive import.
                return nil
            }
        }
        guard !ideas.isEmpty || lines.last(where: { !$0.isEmpty }) == "*No ideas yet*" else { return nil }
        return ImportedIdeaList(id: id, ideas: ideas)
    }

    // MARK: - Markdown Formatting

    private func fileName(for ideaList: IdeaList, unique: Bool) -> String {
        let dateStr = Self.fileDateFormatter.string(from: ideaList.createdDate)
        let title = sanitize(ideaList.prompt.formattedTitle)
        // Bound UTF-8 length even for long custom prompts and emoji.
        var stem = dateStr + " "
        for character in title {
            guard stem.utf8.count + character.utf8.count <= 200 else { break }
            stem.append(character)
        }
        return stem + (unique ? " \(ideaList.id.uuidString)" : "") + ".md"
    }

    private func sanitize(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|#[]")
        return name.components(separatedBy: invalid.union(.controlCharacters)).joined(separator: "-")
    }

    private func formatMarkdown(_ ideaList: IdeaList) -> String {
        let iso = Self.isoFormatter
        let status = ideaList.isComplete ? "completed" : "draft"
        let category = ideaList.prompt.flexibleCategory.name
        let tag = category.lowercased()
            .replacingOccurrences(of: " & ", with: "-")
            .replacingOccurrences(of: " ", with: "-")

        var md = "---\n"
        md += "id: \(ideaList.id.uuidString)\n"
        md += "title: \"\(escapeYAML(ideaList.prompt.formattedTitle))\"\n"
        md += "category: \"\(escapeYAML(category))\"\n"
        md += "status: \(status)\n"
        md += "created: \(iso.string(from: ideaList.createdDate))\n"
        md += "modified: \(iso.string(from: ideaList.modifiedDate))\n"
        md += "tags:\n"
        md += "  - idea-loom\n"
        md += "  - idea-loom/\(tag)\n"
        md += "  - idea-loom/\(status)\n"
        md += "---\n\n"
        md += "# \(singleLine(ideaList.prompt.formattedTitle))\n\n"

        if let help = ideaList.prompt.help, !help.isEmpty {
            md += "> \(singleLine(help))\n\n"
        }

        let filled = ideaList.ideas.filter { !$0.isEmpty }
        if filled.isEmpty {
            md += "*No ideas yet*\n"
        } else {
            for (i, idea) in filled.enumerated() {
                let indented = idea.replacingOccurrences(of: "\n", with: "\n    ")
                md += "\(i + 1). \(indented)\n"
            }
        }

        return md
    }

    private func singleLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
    }

    private func escapeYAML(_ str: String) -> String {
        singleLine(str).replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
