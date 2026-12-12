import Foundation
import SwiftUI

@Observable
class IdeaListViewModel {
    var currentIdeaList: IdeaList?
    var ideas: [String] = []
    var isComplete = false
    var showExportSheet = false
    
    private let persistenceManager = PersistenceManager.shared
    
    init() {}
    
    func startNewList(with prompt: Prompt) {
        resumeDraft(persistenceManager.getDraft(for: prompt) ?? IdeaList(prompt: prompt))
    }

    func resumeDraft(_ draft: IdeaList) {
        currentIdeaList = draft
        ideas = draft.ideas
        isComplete = false
    }

    func refreshAfterImport() {
        guard let current = currentIdeaList else { return }
        guard let updated = persistenceManager.loadList(id: current.id), updated.isComplete == isComplete else { return }
        currentIdeaList = updated
        ideas = updated.ideas
    }

    @discardableResult
    func addIdea(_ text: String) -> Bool {
        guard !isComplete, !isDuplicate(text) else { return false }
        ideas.append(text)
        saveDraft()
        return true
    }
    
    func removeIdea(at index: Int) {
        guard !isComplete, ideas.indices.contains(index) else { return }
        ideas.remove(at: index)
        saveDraft()
    }
    
    @discardableResult
    func updateIdea(at index: Int, with text: String) -> Bool {
        guard !isComplete, ideas.indices.contains(index) else { return true }
        guard !isDuplicate(text, excludingIndex: index) else { return false }
        ideas[index] = text
        saveDraft()
        return true
    }

    func normalized(_ text: String) -> String {
        text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    func isDuplicate(_ text: String, excludingIndex ignored: Int? = nil) -> Bool {
        let normalizedText = normalized(text)
        guard !normalizedText.isEmpty else { return false }

        return ideas.enumerated().contains { index, idea in
            index != ignored && normalized(idea) == normalizedText
        }
    }
    
    @discardableResult
    func saveDraft() -> Bool {
        guard !isComplete, var ideaList = currentIdeaList else { return false }
        ideaList.ideas = ideas
        ideaList.modifiedDate = Date()
        // Reaching the target only enables Done. Until then the vault mirrors a draft.
        ideaList.isComplete = false
        guard persistenceManager.saveDraft(ideaList) else { return false }
        currentIdeaList = ideaList
        return true
    }
    
    func checkIfComplete() -> Bool {
        getProgress() >= 1
    }
    
    func markAsComplete() {
        guard !isComplete, checkIfComplete(), var ideaList = currentIdeaList else { return }
        ideaList.isComplete = true
        // Ensure completion timestamp captured
        ideaList.modifiedDate = Date()
        ideaList.ideas = ideas
        guard persistenceManager.saveCompleted(ideaList) else { return }
        currentIdeaList = ideaList
        isComplete = true
        
        // Post notification for streak tracking
        NotificationCenter.default.post(name: .ideaListCompleted, object: nil)
    }
    
    func exportList() {
        guard currentIdeaList != nil else { return }
        showExportSheet = true
    }
    
    func resetList() {
        currentIdeaList = nil
        ideas = []
        isComplete = false
        showExportSheet = false
    }
    
    func getProgress() -> Double {
        IdeaList.progress(for: ideas, target: currentIdeaList?.prompt.suggestedCount ?? 10)
    }
}
