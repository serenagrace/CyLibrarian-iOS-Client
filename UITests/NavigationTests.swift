import XCTest

final class NavigationTests: XCTestCase {
    private func launch(failOnce: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"] + (failOnce ? ["--ui-testing-fail-once"] : [])
        app.launch()
        return app
    }

    func testGridViewerAndBack() {
        let app = launch()
        let photo = app.buttons["item-0"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 20))
        photo.tap()
        XCTAssertTrue(app.buttons["Info"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["item-0"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["open-sidebar"].tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5))
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 10))
    }

    func testFailedBrowseOffersRetry() {
        let app = launch(failOnce: true)
        let retry = app.buttons["Retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 20))
        retry.tap()
        XCTAssertTrue(app.buttons["item-0"].firstMatch.waitForExistence(timeout: 15))
    }

    func testTaggingDoesNotResetGrid() {
        let app = launch()
        XCTAssertTrue(app.buttons["item-0"].firstMatch.waitForExistence(timeout: 20))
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
        XCTAssertTrue(app.descendants(matching: .any)[identifier].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)[identifier].firstMatch.isHittable)
    }
}
