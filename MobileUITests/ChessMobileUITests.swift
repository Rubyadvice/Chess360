import XCTest

@MainActor
final class ChessMobileUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testTouchPlayAutosaveAndUndo() {
        let app = launch()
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
        let app = launch()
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

    func testSettingsOfferBothBoardsAndWaysToMove() {
        let app = XCUIApplication()
        app.launch()
        openSettings(in: app)
        let start = app.buttons["2D"].isSelected
        XCTAssertTrue(app.switches["tap-to-move"].exists)
        XCTAssertTrue(app.switches["move-assist"].exists)
        app.buttons["2D"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["game-status"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["table-style"].exists)
        openSettings(in: app)
        app.buttons["3D"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["table-style"].waitForExistence(timeout: 8))
        if start {
            openSettings(in: app)
            app.buttons["2D"].tap()
        }
    }

    func testFlatBoardTapsAndDrags() { tapsAndDrags(flat: true) }
    func testTableTapsAndDrags() { tapsAndDrags(flat: false) }

    private func tapsAndDrags(flat: Bool) {
        let app = launch(flat: flat)
        startTwoPlayers(in: app)
        let square = { (name: String) in app.buttons["square-\(name)"] }
        XCTAssertTrue(square("e2").waitForExistence(timeout: 8))
        square("e2").tap()
        wait(for: "value == 'Selected'", on: square("e2"))
        attach("Chosen piece, \(flat ? "2D" : "3D")")
        // Right in front of the chosen piece.
        square("e3").tap()
        wait(for: "label == 'e3, White Pawn'", on: square("e3"))
        square("d7").press(forDuration: 0.1, thenDragTo: square("d5"))
        wait(for: "label == 'd5, Black Pawn'", on: square("d5"))
        // Somewhere it can't go: nothing moves and nothing stays chosen.
        square("g1").press(forDuration: 0.1, thenDragTo: square("g4"))
        wait(for: "label == 'g1, White Knight' AND value != 'Selected'", on: square("g1"))
    }

    func testTapToMoveCanBeTurnedOff() {
        for flat in [true, false] {
            let app = launch(flat: flat, tapToMove: false)
            startTwoPlayers(in: app)
            let pawn = app.buttons["square-e2"], e4 = app.buttons["square-e4"]
            XCTAssertTrue(pawn.waitForExistence(timeout: 8))
            pawn.tap()
            sleep(1)
            XCTAssertNotEqual(pawn.value as? String, "Selected")
            pawn.press(forDuration: 0.1, thenDragTo: e4)
            wait(for: "label == 'e4, White Pawn'", on: e4)
            app.terminate()
        }
    }

    /// A tap just past the edge of a pawn's square: its own square normally, the pawn with Move Assist.
    func testMoveAssistReachesForNearbyPieces() {
        for flat in [true, false] {
            for assist in [false, true] {
                let app = launch(flat: flat, assist: assist)
                startTwoPlayers(in: app)
                let pawn = app.buttons["square-e2"], ahead = app.buttons["square-e3"]
                XCTAssertTrue(pawn.waitForExistence(timeout: 8))
                sleep(1)
                ahead.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: flat ? 0.88 : 0.6)).tap()
                sleep(1)
                XCTAssertEqual(pawn.value as? String == "Selected", assist, "\(flat ? "2D" : "3D"), assist \(assist)")
                app.terminate()
            }
        }
    }

    func testFullStrengthReplies() {
        let app = launch()
        openNewGame(in: app)
        choosePlayers("Play as White", in: app)
        choose("Full Strength", from: "new-level", in: app)
        XCTAssertTrue(app.staticTexts["Always plays its best move, and thinks for up to five seconds."].waitForExistence(timeout: 5))
        app.buttons["start-new-game"].tap()
        // Off the beaten track, so it has to think.
        for (from, to) in [("h2", "h4"), ("h1", "h3"), ("a2", "a3")] {
            let source = app.buttons["square-\(from)"], target = app.buttons["square-\(to)"]
            XCTAssertTrue(source.waitForExistence(timeout: 8))
            source.tap()
            wait(for: "value == 'Legal destination'", on: target)
            target.tap()
            wait(for: "label CONTAINS ', White '", on: target)
            let asked = Date()
            wait(for: "label CONTAINS 'White to move' OR label CONTAINS 'White in check'", on: status(in: app), timeout: 15)
            print("FULL STRENGTH: replied in \(Date().timeIntervalSince(asked)) s")
            if app.buttons["square-h3"].label.contains("Black") { return }
        }
    }

    func testKnownEloIsOptionalCheckedAndRemembered() {
        let app = launch()
        openNewGame(in: app)
        choosePlayers("Play as White", in: app)
        choose("Matches you", from: "new-level", in: app)
        let elo = app.textFields["your-elo"], start = app.buttons["start-new-game"]
        XCTAssertTrue(elo.waitForExistence(timeout: 5))
        // Replaces the number from an earlier run, if there is one.
        elo.tap()
        elo.typeText("50")
        XCTAssertEqual(elo.value as? String, "50")
        XCTAssertFalse(start.isEnabled)
        elo.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "15007")
        XCTAssertEqual(elo.value as? String, "1500")
        XCTAssertTrue(start.isEnabled)
        attach("Known Elo")
        start.tap()
        let e2 = app.buttons["square-e2"]
        XCTAssertTrue(e2.waitForExistence(timeout: 8))
        e2.tap()
        app.buttons["square-e4"].tap()
        wait(for: "label == 'e4, White Pawn'", on: app.buttons["square-e4"])
        wait(for: "label CONTAINS 'White to move'", on: status(in: app), timeout: 15)
        app.terminate()

        let again = launch()
        openNewGame(in: again)
        XCTAssertTrue(again.textFields["your-elo"].waitForExistence(timeout: 5))
        XCTAssertEqual(again.textFields["your-elo"].value as? String, "1500")
        choose("Club", from: "new-level", in: again)
        XCTAssertFalse(again.textFields["your-elo"].exists)
        choose("Matches you", from: "new-level", in: again)
        // Tapping the number selects it, so typing replaces it.
        again.textFields["your-elo"].tap()
        again.textFields["your-elo"].typeText("1620")
        XCTAssertEqual(again.textFields["your-elo"].value as? String, "1620")
    }

    /// A whole game against the opponent that adapts, following every hint or moving at random.
    /// Takes minutes, so it only runs when asked: TEST_RUNNER_FULL_GAME=hints or random.
    func testFullGameAgainstMatchedOpponent() throws {
        let style = ProcessInfo.processInfo.environment["FULL_GAME"]
        try XCTSkipIf(style == nil, "Set TEST_RUNNER_FULL_GAME to hints or random")
        let app = launch()
        openNewGame(in: app)
        choosePlayers("Play as White", in: app)
        choose("Matches you", from: "new-level", in: app)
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

    /// Starts the app with these settings, whatever was left behind on the simulator.
    private func launch(flat: Bool = false, tapToMove: Bool = true, assist: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ChessMobile.woodenBoard", flat ? "NO" : "YES", "-ChessMobile.tapToMove", tapToMove ? "YES" : "NO",
                               "-ChessMobile.moveAssist", assist ? "YES" : "NO"]
        app.launch()
        return app
    }

    private func startTwoPlayers(in app: XCUIApplication) {
        openNewGame(in: app)
        choosePlayers("Two players", in: app)
        app.buttons["start-new-game"].tap()
    }

    private func openSettings(in app: XCUIApplication) {
        let menu = app.buttons["game-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.buttons["2D"].waitForExistence(timeout: 5))
    }

    private func attach(_ name: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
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

    private func choosePlayers(_ selection: String, in app: XCUIApplication) { choose(selection, from: "new-players", in: app) }

    private func choose(_ selection: String, from picker: String, in app: XCUIApplication) {
        let picker = app.descendants(matching: .any).matching(identifier: picker).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        picker.tap()
        let choice = app.descendants(matching: .any).matching(identifier: selection).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
    }
}
