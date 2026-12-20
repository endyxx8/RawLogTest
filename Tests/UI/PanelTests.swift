import XCTest

/// Lišta nad obrazem se musí dát zavřít, aniž by se vypnul výřez.
final class PanelTests: XCTestCase {
    func testGuidePanelClosesAndReopens() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "landscape-guide"]
        app.launch()

        let close = app.buttons["Zavřít lištu"], guide = app.buttons["Výřez"]
        XCTAssertTrue(close.waitForExistence(timeout: 40), "lišta se neotevřela")
        sleep(4) // otočení obrazovky

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3), "klepnutí do obrazu nezavřelo lištu")
        XCTAssertTrue(guide.isSelected, "výřez se vypnul")

        guide.press(forDuration: 0.8)
        XCTAssertTrue(close.waitForExistence(timeout: 3), "podržení neotevřelo lištu")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3), "křížek nezavřel lištu")
        XCTAssertTrue(guide.isSelected, "výřez se vypnul")

        guide.press(forDuration: 0.8)
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        guide.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3), "tlačítko nezavřelo lištu")
        XCTAssertTrue(guide.isSelected, "výřez se vypnul")
        guide.tap()
        XCTAssertFalse(guide.isSelected, "výřez nejde vypnout")
    }

    func testPresetAndCleanMode() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "landscape-presets"]
        app.launch()

        let close = app.buttons["Zavřít lištu"], guide = app.buttons["Výřez"]
        XCTAssertTrue(close.waitForExistence(timeout: 40), "lišta se neotevřela")
        sleep(4)

        func format(_ text: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Předvolby' AND label CONTAINS %@", text)).firstMatch
        }
        func card(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        }
        card("YouTube 16:9").tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3), "předvolba nezavřela lištu")
        XCTAssertTrue(format("25 fps · 4K 16:9").waitForExistence(timeout: 5), "předvolba nezměnila formát")
        XCTAssertFalse(guide.isSelected, "výřez měl zmizet")

        app.buttons["Čistý režim"].tap()
        XCTAssertTrue(app.buttons["Nastavení"].waitForNonExistence(timeout: 3), "ovládání nezmizelo")
        XCTAssertTrue(app.buttons["Spustit záznam"].isHittable, "v čistém režimu chybí záznam")
        app.buttons["Zobrazit ovládání"].tap()
        XCTAssertTrue(app.buttons["Nastavení"].waitForExistence(timeout: 3), "ovládání se nevrátilo")

        format("25 fps").tap()
        XCTAssertTrue(close.waitForExistence(timeout: 3), "předvolby nejdou otevřít")
        card("Cinematic 2.39").tap()
        XCTAssertTrue(format("24 fps · Open Gate 4K").waitForExistence(timeout: 5), "předvolba nezměnila formát")
        XCTAssertTrue(guide.isSelected, "výřez se nezapnul")
    }
}
