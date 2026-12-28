import XCTest

final class NavigationTests: XCTestCase {
    private let first = "item-00000000-0000-0000-0000-000000000001"
    private func launch(failOnce: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"] + (failOnce ? ["--ui-testing-fail-once"] : [])
        app.launch()
        return app
    }

    func testGridViewerAndBack() {
        let app = launch()
        let photo = app.buttons[first].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 20))
        photo.tap()
        XCTAssertTrue(app.buttons["Info"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons[first].firstMatch.waitForExistence(timeout: 10))
        app.buttons["open-sidebar"].tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5))
        app.scrollViews["sidebar"].swipeUp()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 10))
    }

    func testFailedBrowseOffersRetry() {
        let app = launch(failOnce: true)
        let retry = app.buttons["Retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 20))
        retry.tap()
        XCTAssertTrue(app.buttons[first].firstMatch.waitForExistence(timeout: 15))
    }

    func testTaggingDoesNotResetGrid() {
        let app = launch()
        XCTAssertTrue(app.buttons[first].firstMatch.waitForExistence(timeout: 20))
        app.swipeUp()
        app.swipeUp()
        let candidates = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'item-'"))
        guard let photo = candidates.allElementsBoundByIndex.first(where: { $0.isHittable }) else {
            return XCTFail("No visible photo")
        }
        let identifier = photo.identifier
        photo.press(forDuration: 0.8)
        app.buttons["Tag"].tap()
        let input = app.alerts.textFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("baseball")
        app.alerts.buttons["Apply"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["Tag"])
        waitForExpectations(timeout: 10)
        XCTAssertTrue(app.descendants(matching: .any)[identifier].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)[identifier].firstMatch.isHittable)
    }

    func testArchivePinsSurvivingPhoto() {
        let app = launch()
        XCTAssertTrue(app.buttons[first].firstMatch.waitForExistence(timeout: 20))
        app.swipeUp()
        app.swipeUp()
        let visible = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'item-'"))
            .allElementsBoundByIndex.filter { $0.isHittable }
        guard visible.count >= 2 else { return XCTFail("Need two visible photos") }
        let survivorID = visible[1].identifier
        let before = visible[1].frame.minY
        visible[0].press(forDuration: 0.8)
        app.buttons["Archive"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["Archive"])
        waitForExpectations(timeout: 10)
        let survivor = app.buttons[survivorID].firstMatch
        XCTAssertTrue(survivor.waitForExistence(timeout: 10))
        XCTAssertTrue(survivor.isHittable)
        XCTAssertEqual(survivor.frame.minY, before, accuracy: 40)
    }

    func testDrawerPartialSwipeStaysOpen() {
        let app = launch()
        app.buttons["open-sidebar"].tap()
        let panel = app.scrollViews["sidebar"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        panel.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3))
            .press(forDuration: 0.1, thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.3)),
                   withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(app.buttons["Ingest"].isHittable)
        panel.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.3))
            .press(forDuration: 0.1, thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.3)),
                   withVelocity: .slow, thenHoldForDuration: 0.2)
        expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: app.buttons["open-sidebar"])
        waitForExpectations(timeout: 5)
    }
}
