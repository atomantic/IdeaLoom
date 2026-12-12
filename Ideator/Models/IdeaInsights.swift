import Foundation

/// Compute history aggregates once per refresh, independent of SwiftUI redraws.
struct IdeaInsights {
    typealias CategoryStats = (count: Int, icon: String, color: String)

    private(set) var listCount = 0
    private(set) var totalIdeas = 0
    private(set) var starredCount = 0
    private(set) var countsByDay: [Date: Int] = [:]
    private(set) var weekdayCounts = [Int](repeating: 0, count: 7)
    private(set) var topCategories: [(key: String, value: CategoryStats)] = []

    init(completed: [IdeaList] = [], starredKeys: Set<String> = [], calendar: Calendar = .current) {
        var categories: [String: CategoryStats] = [:]
        for list in completed where list.isComplete {
            listCount += 1
            for idea in list.ideas where idea.contains(where: { !$0.isWhitespace }) {
                totalIdeas += 1
            }

            let day = calendar.startOfDay(for: list.completionDate)
            countsByDay[day, default: 0] += 1
            weekdayCounts[calendar.component(.weekday, from: day) - 1] += 1
            let category = list.prompt.flexibleCategory
            categories[category.name, default: (0, category.icon, category.color)].count += 1
        }
        topCategories = Array(categories.sorted {
            $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
        }.prefix(6))
        starredCount = BestIdea.collect(from: completed, starredKeys: starredKeys).count
    }

    func weeklyCount(starting weekStart: Date, calendar: Calendar = .current) -> Int {
        (0..<7).reduce(0) { total, offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: weekStart) else { return total }
            return total + (countsByDay[calendar.startOfDay(for: day)] ?? 0)
        }
    }
}
