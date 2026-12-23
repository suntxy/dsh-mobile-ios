import XCTest
@testable import DshMobile

@MainActor
final class SwipeNavigationTests: XCTestCase {
    func testMainTabsForwardAndSettingsSubpageBack() {
        let app = AppState()
        XCTAssertEqual(app.mainTab, .chat)

        // No previous page at the first tab.
        app.swipeBack()
        XCTAssertEqual(app.mainTab, .chat)

        app.swipeForward()
        XCTAssertEqual(app.mainTab, .schedules)
        app.swipeForward()
        XCTAssertEqual(app.mainTab, .settings)
        app.swipeForward() // last tab: no-op
        XCTAssertEqual(app.mainTab, .settings)

        app.settingsSubpage = "notifications"
        app.swipeForward() // never jumps out of a sub-page on forward swipe
        XCTAssertEqual(app.mainTab, .settings)
        XCTAssertEqual(app.settingsSubpage, "notifications")

        app.swipeBack() // sub-page → Settings root
        XCTAssertEqual(app.mainTab, .settings)
        XCTAssertNil(app.settingsSubpage)

        app.swipeBack() // Settings root → previous main tab
        XCTAssertEqual(app.mainTab, .schedules)

        app.swipeBack()
        XCTAssertEqual(app.mainTab, .chat)
    }

    func testScheduleResultsBackGoesToTasksBeforeLeavingTab() {
        let app = AppState()
        app.mainTab = .schedules
        app.scheduleSection = .results

        app.swipeBack()
        XCTAssertEqual(app.scheduleSection, .tasks)
        XCTAssertEqual(app.mainTab, .schedules)

        app.swipeBack()
        XCTAssertEqual(app.mainTab, .chat)
        XCTAssertEqual(app.scheduleSection, .tasks)
    }

    func testRouteAndDrawerTakePriorityOverTabs() {
        let app = AppState()
        app.mainTab = .schedules
        app.openRoute(.jobs)
        app.swipeForward()
        XCTAssertEqual(app.route, .jobs)
        XCTAssertEqual(app.mainTab, .schedules)
        app.swipeBack()
        XCTAssertNil(app.route)
        XCTAssertEqual(app.mainTab, .schedules)

        // Nested full-screen route: back returns to the previous route first.
        app.openRoute(.file("report.md"))
        app.openRoute(.result("r1"))
        app.swipeBack()
        XCTAssertEqual(app.route, .file("report.md"))
        app.swipeBack()
        XCTAssertNil(app.route)

        // The groups drawer closes before a tab change.
        app.showGroups = true
        app.swipeForward()
        XCTAssertTrue(app.showGroups)
        app.swipeBack()
        XCTAssertFalse(app.showGroups)
        XCTAssertEqual(app.mainTab, .schedules)

        // While the drawer is open, a forward swipe does nothing.
        app.showGroups = true
        app.swipeForward()
        XCTAssertEqual(app.mainTab, .schedules)
        XCTAssertTrue(app.showGroups)
    }
}
