import Foundation

struct IdeaList: Identifiable, Codable {
    let id: UUID
    let prompt: Prompt
    var ideas: [String]
    let createdDate: Date
    var modifiedDate: Date
    var isComplete: Bool
    // Older lists used the last edit date as their completion date. Preserve
    // that value before the first local edit or import after upgrading.
    var completedAt: Date?
    var completionDate: Date { completedAt ?? modifiedDate }
    
    init(
        id: UUID = UUID(),
        prompt: Prompt,
        ideas: [String] = [],
        createdDate: Date = Date(),
        modifiedDate: Date = Date(),
        isComplete: Bool = false
    ) {
        self.id = id
        self.prompt = prompt
        self.ideas = ideas
        self.createdDate = createdDate
        self.modifiedDate = modifiedDate
        self.isComplete = isComplete
    }
    
    var progress: Double {
        Self.progress(for: ideas, target: prompt.suggestedCount)
    }

    static func progress(for ideas: [String], target: Int) -> Double {
        let filled = ideas.count { $0.contains { !$0.isWhitespace } }
        return min(1, Double(filled) / Double(max(1, target)))
    }
    
    var formattedForExport: String {
        var output = "Idea Loom List: \(prompt.formattedTitle)\n"
        output += "Category: \(prompt.flexibleCategory.name)\n"
        output += "Created: \(createdDate.formatted(date: .long, time: .shortened))\n\n"
        
        for (index, idea) in ideas.enumerated() {
            if !idea.isEmpty {
                output += "\(index + 1). \(idea)\n"
            }
        }
        return output
    }
}
