import XCTest
@testable import Ideator

final class WidgetDataStoreTests: XCTestCase {
    func testTimelineAdvancesPromptAndExpiresStreakWithoutAnAppLaunch() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        let afterGap = try XCTUnwrap(calendar.date(byAdding: .day, value: 2, to: today))
        let nextWeek = try XCTUnwrap(calendar.date(byAdding: .day, value: 7, to: today))
        let snapshot = WidgetDataStore(streak: 4, lastCompletion: today, total: 8, starting: today) { date in
            .init(text: date == today ? "First" : "Another", category: "Creative", icon: "star")
        }
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(WidgetDataStore.self, from: data)

        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.prompt(on: today)?.text, "First")
        XCTAssertTrue(decoded.completed(on: today))
        XCTAssertEqual(decoded.streak(on: today), 4)
        XCTAssertEqual(decoded.prompt(on: tomorrow)?.text, "Another")
        XCTAssertFalse(decoded.completed(on: tomorrow))
        XCTAssertEqual(decoded.streak(on: tomorrow), 4)
        XCTAssertEqual(decoded.streak(on: afterGap), 0)
        XCTAssertNil(decoded.prompt(on: nextWeek))
    }

    func testEmptySnapshotDoesNotReportCompletion() {
        let now = Date()
        let snapshot = WidgetDataStore(streak: 0, lastCompletion: nil, total: 0, starting: now) { _ in nil }
        XCTAssertNil(snapshot.prompt(on: now))
        XCTAssertFalse(snapshot.completed(on: now))
        XCTAssertEqual(snapshot.streak(on: now), 0)
    }
}
