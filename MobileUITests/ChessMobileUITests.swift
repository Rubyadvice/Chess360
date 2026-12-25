import XCTest

@MainActor
final class ChessMobileUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testTouchPlayAutosaveAndUndo() {
        let app = XCUIApplication()
        app.launch()
        openNewGame(in: app)
        choosePlayers("Two players", in: app)
        app.buttons["start-new-game"].tap()

        let pawn = app.buttons["square-e2"]
        XCTAssertTrue(pawn.waitForExistence(timeout: 5))
        pawn.tap()
        let e4 = app.buttons["square-e4"]
        wait(for: "value == 'Legal destination'", on: e4)
        e4.tap()
        wait(for: "label == 'e4, White Pawn'", on: e4)
        wait(for: "label CONTAINS 'Black to move'", on: status(in: app))

        app.terminate()
        app.launch()
        XCTAssertTrue(e4.waitForExistence(timeout: 10))
        wait(for: "label == 'e4, White Pawn'", on: e4)
        app.buttons["undo"].tap()
        wait(for: "label == 'e2, White Pawn'", on: pawn)
        wait(for: "label CONTAINS 'White to move'", on: status(in: app))

        let before = pawn.frame
        control("flip", in: app)
        // The controls stay open for more; a tap elsewhere puts them away.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96)).tap()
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
        openNewGame(in: app)
        choosePlayers("Play as White", in: app)
        app.buttons["start-new-game"].tap()
        let e2 = app.buttons["square-e2"]
        XCTAssertTrue(e2.waitForExistence(timeout: 5))
        e2.tap()
        wait(for: "value == 'Legal destination'", on: app.buttons["square-e4"])
        app.buttons["square-e4"].tap()
        wait(for: "label == 'e4, White Pawn'", on: app.buttons["square-e4"])
        wait(for: "label CONTAINS 'White to move'", on: status(in: app), timeout: 15)
        control("hint", in: app)
        let highlighted = app.buttons.matching(NSPredicate(format: "value == %@", "Suggested move")).firstMatch
        XCTAssertTrue(highlighted.waitForExistence(timeout: 15))
    }

    /// A whole game against the opponent that adapts, following every hint or moving at random.
    /// Takes minutes, so it only runs when asked: TEST_RUNNER_FULL_GAME=hints or random.
    func testFullGameAgainstMatchedOpponent() throws {
        let style = ProcessInfo.processInfo.environment["FULL_GAME"]
        try XCTSkipIf(style == nil, "Set TEST_RUNNER_FULL_GAME to hints or random")
        let app = XCUIApplication()
        app.launch()
        openNewGame(in: app)
        choosePlayers("Play as White", in: app)
        XCTAssertTrue(app.staticTexts["Adapts to you and plays for an exciting game."].exists)
        app.buttons["start-new-game"].tap()
        let status = status(in: app)
        var slowest = 0.0
        for turn in 1...150 {
            let asked = Date()
            wait(for: "label MATCHES '.*(White to move|White in check|White wins|Black wins|Draw).*'", on: status, timeout: 20)
            if turn > 1 { slowest = max(slowest, Date().timeIntervalSince(asked)) }
            if ["White wins", "Black wins", "Draw"].contains(where: status.label.contains) {
                print("FULL GAME: \(status.label) after \(turn - 1) turns; slowest reply \(slowest) s")
                let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                screenshot.name = "Finished game"
                screenshot.lifetime = .keepAlways
                add(screenshot)
                return
            }
            var moved = ""
            if style == "hints" {
                control("hint", in: app)
                let suggested = app.buttons.matching(NSPredicate(format: "value == %@", "Suggested move"))
                XCTAssertTrue(suggested.firstMatch.waitForExistence(timeout: 15))
                let squares = suggested.allElementsBoundByIndex.map { (id: $0.identifier, mine: $0.label.contains("White")) }
                guard let from = squares.first(where: \.mine), let to = squares.first(where: { !$0.mine }) else {
                    return XCTFail("The hint doesn't show a move: \(squares)")
                }
                moved = from.id
                app.buttons[from.id].tap()
                wait(for: "value == 'Legal destination'", on: app.buttons[to.id])
                app.buttons[to.id].tap()
            } else {
                let pieces = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", ", White ")).allElementsBoundByIndex
                    .map(\.identifier).shuffled()
                for piece in pieces {
                    app.buttons[piece].tap()
                    let target = app.buttons.matching(NSPredicate(format: "value == %@", "Legal destination")).firstMatch
                    guard target.waitForExistence(timeout: 0.5) else { continue }
                    // A piece behind another can't be aimed at; the tap takes its neighbour.
                    moved = app.buttons.matching(NSPredicate(format: "value == 'Selected'")).firstMatch.identifier
                    target.tap()
                    break
                }
            }
            // Until the move is made it still says White to move.
            let queen = app.buttons["White Queen"].exists ? app.buttons["White Queen"] : app.buttons["Queen"]
            if queen.exists { queen.tap() }
            wait(for: "NOT label CONTAINS ', White '", on: app.buttons[moved])
        }
        XCTFail("The game didn't end")
    }

    private func wait(for condition: String, on element: XCUIElement, timeout: TimeInterval = 8) {
        wait(for: [expectation(for: NSPredicate(format: condition), evaluatedWith: element)], timeout: timeout)
    }

    /// The name plate, which reads out the app's name and the state of the game together.
    private func status(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH[c] 'Vienna Chess, '")).firstMatch
    }

    private func openNewGame(in app: XCUIApplication) {
        let menu = app.buttons["game-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        let new = app.buttons["New Game"]
        XCTAssertTrue(new.waitForExistence(timeout: 5))
        new.tap()
    }

    /// Presses one of the table controls, which close again by themselves.
    private func control(_ name: String, in app: XCUIApplication) {
        app.buttons["game-controls"].tap()
        let button = app.buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertTrue(button.isEnabled)
        button.tap()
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
