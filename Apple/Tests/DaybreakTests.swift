import XCTest
@testable import ToodleDo

final class DaybreakTests: XCTestCase {
    func testNavSwapsAndClearsOnlyRemovedLists() {
        var slots = NavigationSlots()
        slots.assign("personal", at: 4)
        slots.assign("today", at: 1)
        XCTAssertEqual(slots.ids, ["work", "today", "", "", "personal"])
        slots.reconcile(["today", "personal"])
        XCTAssertEqual(slots.ids, ["", "today", "", "", "personal"])
    }

    func testAutoIconFollowsNameUnlessOverridden() {
        var list = ToodleList(name: "Work projects")
        XCTAssertEqual(list.symbol, "briefcase")
        list.name = "Grocery shopping"
        XCTAssertEqual(list.symbol, "cart")
        list.icon = "heart"
        XCTAssertEqual(list.symbol, "heart")
    }

    func testDailyRolloverAndSmartLists() throws {
        let now = Date.now
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: now))
        var item = Toodle(listId: "home", title: "Shop", starred: true, day: Toodle.dateKey(now))
        XCTAssertTrue(item.matches("important"))
        XCTAssertTrue(item.matches("today", now: now))
        XCTAssertFalse(item.matches("today", now: tomorrow))
        item.dueDate = Toodle.dateKey(now)
        XCTAssertTrue(item.matches("today", now: tomorrow))
        XCTAssertTrue(item.matches("planned"))
        item.done = true
        XCTAssertFalse(item.matches("today", now: tomorrow))
    }

    func testWidgetOnlyPublishesBoundedOpenPreviews() throws {
        let now = Date.now
        var tasks = (1...6).map {
            Toodle(listId: "work", title: "Task \($0)", notes: "Hidden notes", day: Toodle.dateKey(now))
        }
        tasks[0].done = true
        tasks[5].priority = "urgent"
        let preview = WidgetSnapshot.days(tasks, now: now)
        XCTAssertEqual(preview.count, 7)
        XCTAssertEqual(preview.first?.next?.priority, "urgent")
        XCTAssertEqual(preview.first?.today.first?.id, tasks[5].id)
        XCTAssertEqual(preview.first?.count, 5)
        XCTAssertEqual(preview.first?.today.count, 3)
        XCTAssertEqual(preview.last?.count, 0)
        let json = String(decoding: try JSONEncoder().encode(preview), as: UTF8.self)
        XCTAssertFalse(json.contains("Hidden notes"))
        XCTAssertFalse(json.contains("Task 1"))
    }
}
