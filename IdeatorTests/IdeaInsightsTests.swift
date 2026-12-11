import XCTest
@testable import Ideator

final class IdeaInsightsTests: XCTestCase {
    private let prompt = Prompt(text: "Test", category: .creative)

    func testBestIdeasMatchExistingStarsOncePerListAndPreserveOrder() {
        let first = IdeaList(prompt: prompt, ideas: ["  Beta\n", "Alpha", "Beta", "  "], isComplete: true)
        let second = IdeaList(prompt: prompt, ideas: ["Alpha"], isComplete: true)
        let draft = IdeaList(prompt: prompt, ideas: ["Draft"])
        let starred: Set<String> = [
            "\(first.id):Alpha", "\(first.id):Beta", "\(first.id):", "\(first.id):Before edit",
            "\(second.id):Alpha", "\(draft.id):Draft", "\(UUID()):Deleted list"
        ]
        let lists = [first, second, draft]
        let best = BestIdea.collect(from: lists, starredKeys: starred)

        XCTAssertEqual(best.map(\.key), ["\(first.id):Beta", "\(first.id):Alpha", "\(second.id):Alpha"])
        XCTAssertEqual(best.map(\.ideaText), ["Beta", "Alpha", "Alpha"])
        let insights = IdeaInsights(completed: lists, starredKeys: starred)
        XCTAssertEqual(insights.starredCount, best.count)
        XCTAssertEqual(insights.listCount, 2)
        XCTAssertEqual(insights.totalIdeas, 4)
        XCTAssertEqual(insights.topCategories.first?.value.count, 2)
    }

    func testWeeklyCountsIncludeOnlySevenCalendarDaysAcrossDaylightSavingTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let lists = try [-1, 0, 0, 6, 7].map { offset in
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: start))
            return IdeaList(prompt: prompt, modifiedDate: date, isComplete: true)
        }
        let insights = IdeaInsights(completed: lists, calendar: calendar)

        XCTAssertEqual(insights.countsByDay[start], 2)
        XCTAssertEqual(insights.weekdayCounts, [3, 0, 0, 0, 0, 0, 2])
        XCTAssertEqual(insights.weeklyCount(starting: start, calendar: calendar), 3)
        let later = try XCTUnwrap(calendar.date(byAdding: .day, value: 14, to: start))
        XCTAssertEqual(insights.weeklyCount(starting: later, calendar: calendar), 0)
    }
}
