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
}
