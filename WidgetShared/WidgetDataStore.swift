import Foundation

/// A single App Group value keeps the prompt and streak consistent across processes.
struct WidgetDataStore: Codable, Equatable {
    struct DailyPrompt: Codable, Equatable {
        let text: String
        let category: String
        let icon: String
    }

    static let scheduleDays = 7
    private static let suite = UserDefaults(suiteName: "group.net.shadowpuppet.ideator")
    private static let key = "widget_snapshot"

    let streak: Int
    let lastCompletion: Date?
    let total: Int
    private let prompts: [Int: DailyPrompt]

    init(streak: Int, lastCompletion: Date?, total: Int, starting date: Date,
         dailyPrompt: (Date) -> DailyPrompt?) {
        self.streak = streak
        self.lastCompletion = lastCompletion
        self.total = total
        // WidgetKit can advance the prompt without launching the main app.
        let calendar = Calendar.current
        var prompts: [Int: DailyPrompt] = [:]
        for offset in 0..<Self.scheduleDays {
            guard let day = calendar.date(byAdding: .day, value: offset, to: date),
                  let key = calendar.ordinality(of: .day, in: .era, for: day) else { continue }
            prompts[key] = dailyPrompt(day)
        }
        self.prompts = prompts
    }

    func prompt(on date: Date) -> DailyPrompt? {
        guard let key = Calendar.current.ordinality(of: .day, in: .era, for: date) else { return nil }
        return prompts[key]
    }

    func completed(on date: Date) -> Bool {
        guard let lastCompletion else { return false }
        return Calendar.current.isDate(lastCompletion, inSameDayAs: date)
    }

    func streak(on date: Date) -> Int {
        guard let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: date) else { return 0 }
        return completed(on: date) || completed(on: yesterday) ? streak : 0
    }

    static func load() -> Self? {
        guard let data = suite?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func saveIfChanged() -> Bool {
        guard let suite = Self.suite, self != Self.load(), let data = try? JSONEncoder().encode(self) else {
            return false
        }
        suite.set(data, forKey: Self.key)
        return true
    }
}
