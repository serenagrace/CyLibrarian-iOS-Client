import XCTest

final class NavigationTests: XCTestCase {
    private let first = "item-00000000-0000-0000-0000-000000000001"
    private func launch(failOnce: Bool = false, textConflict: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"] + (failOnce ? ["--ui-testing-fail-once"] : [])
            + (textConflict ? ["--ui-testing-text-conflict"] : [])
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

    func testArchivingAllLoadedPhotosContinuesPaging() {
        let app = launch()
        XCTAssertTrue(app.buttons[first].firstMatch.waitForExistence(timeout: 20))
        tapOnScreen(app.buttons["Browse options"], in: app)
        app.buttons["Select all loaded"].tap()
        let title = app.navigationBars.element(boundBy: 0).identifier
        guard let count = Int(title.split(separator: " ").first ?? "") else {
            return XCTFail("Selection count missing: \(title)")
        }
        app.buttons["Archive"].tap()
        let next = app.buttons[String(format: "item-00000000-0000-0000-0000-%012d", count + 1)].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons[first].exists)
    }

    func testDrawerPartialSwipeStaysOpen() {
        let app = launch()
        app.buttons["open-sidebar"].tap()
        let panel = app.scrollViews["sidebar"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        panel.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3))
            .press(forDuration: 0.1, thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.3)),
                   withVelocity: .slow, thenHoldForDuration: 0.2)
        tapOnScreen(app.buttons["Photos"], in: app)
        XCTAssertTrue(app.buttons[first].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(panel.exists)
        app.buttons["open-sidebar"].tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        panel.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.3))
            .press(forDuration: 0.1, thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.3)),
                   withVelocity: .slow, thenHoldForDuration: 0.2)
        expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: app.buttons["open-sidebar"])
        waitForExpectations(timeout: 5)
    }

    func testTextPagesAndEditing() {
        let app = launch()
        openText(app)
        XCTAssertTrue(app.staticTexts["First page."].waitForExistence(timeout: 10))
        app.buttons["Next"].tap()
        XCTAssertTrue(app.staticTexts["Second page."].waitForExistence(timeout: 10))
        app.buttons["Edit loaded text"].tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("edited")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'edited'")).firstMatch.waitForExistence(timeout: 10))
    }

    func testTextConflictKeepsDraft() {
        let app = launch(textConflict: true)
        openText(app)
        let edit = app.buttons["Edit loaded text"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()
        app.textViews.firstMatch.tap()
        app.textViews.firstMatch.typeText("preserve")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.alerts["Unable to save text"].waitForExistence(timeout: 10))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue((app.textViews.firstMatch.value as? String)?.contains("preserve") == true)
    }

    func testUploadErrorKeepsSubmissionOpen() {
        let app = launch()
        app.buttons["Upload"].tap()
        let field = app.textFields["https://example.com/item"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("invalid")
        app.buttons["Submit URL"].tap()
        XCTAssertTrue(app.alerts["Upload failed"].waitForExistence(timeout: 10))
        app.alerts.buttons["OK"].tap()
        XCTAssertEqual(field.value as? String, "invalid")
        XCTAssertTrue(app.buttons["Submit URL"].exists)
    }

    private func openText(_ app: XCUIApplication) {
        app.buttons["open-sidebar"].tap()
        let text = app.buttons["Text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        tapOnScreen(text, in: app)
        let item = app.buttons[first].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.tap()
    }

    private func tapOnScreen(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        let frame = element.frame
        XCTAssertTrue(app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)))
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
}
