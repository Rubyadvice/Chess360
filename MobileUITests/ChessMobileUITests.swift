import XCTest

@MainActor
final class ChessMobileUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testTouchPlayAutosaveAndUndo() {
        let app = XCUIApplication()
        app.launch()
        let options = app.buttons["new-game"]
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        options.tap()
        choosePlayers("Two players", in: app)
        app.buttons["start-new-game"].tap()

        let pawn = app.buttons["square-e2"]
        XCTAssertTrue(pawn.waitForExistence(timeout: 5))
        pawn.tap()
        let e4 = app.buttons["square-e4"]
        XCTAssertEqual(e4.value as? String, "Legal destination")
        e4.tap()
        XCTAssertEqual(e4.label, "e4, White Pawn")
        XCTAssertEqual(app.staticTexts["game-status"].label, "Black to move")

        app.terminate()
        app.launch()
        XCTAssertTrue(e4.waitForExistence(timeout: 10))
        XCTAssertEqual(e4.label, "e4, White Pawn")
        app.buttons["undo"].tap()
        XCTAssertEqual(pawn.label, "e2, White Pawn")
        XCTAssertEqual(app.staticTexts["game-status"].label, "White to move")

        let before = pawn.frame
        app.buttons["flip"].tap()
        XCTAssertNotEqual(before.midX, pawn.frame.midX)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(pawn.waitForExistence(timeout: 8))
        XCTAssertTrue(pawn.isHittable)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Chess in landscape"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testComputerRepliesAndHintHighlightsBoard() {
        let app = XCUIApplication()
        app.launch()
        let new = app.buttons["new-game"]
        XCTAssertTrue(new.waitForExistence(timeout: 10))
        new.tap()
        choosePlayers("Play as White", in: app)
        app.buttons["start-new-game"].tap()
        let e2 = app.buttons["square-e2"]
        XCTAssertTrue(e2.waitForExistence(timeout: 5))
        e2.tap()
        app.buttons["square-e4"].tap()
        let humanTurn = expectation(for: NSPredicate(format: "label == %@", "White to move"),
                                    evaluatedWith: app.staticTexts["game-status"])
        wait(for: [humanTurn], timeout: 15)
        XCTAssertEqual(app.buttons["square-e4"].label, "e4, White Pawn")
        XCTAssertTrue(app.buttons["hint"].isEnabled)
        app.buttons["hint"].tap()
        let highlighted = app.buttons.matching(NSPredicate(format: "value == %@", "Suggested move")).firstMatch
        XCTAssertTrue(highlighted.waitForExistence(timeout: 15))
    }

    private func choosePlayers(_ selection: String, in app: XCUIApplication) {
        let players = app.descendants(matching: .any).matching(identifier: "new-players").firstMatch
        XCTAssertTrue(players.waitForExistence(timeout: 8))
        players.tap()
        let choice = app.descendants(matching: .any).matching(identifier: selection).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
    }
}
