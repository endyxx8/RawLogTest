import XCTest

/// Klapka, výběr vzhledu při natáčení a mikrofon.
final class SlateTests: XCTestCase {
    /// Zapnout, změnit scénu a zkontrolovat, co ukazuje obraz.
    func testSlate() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "landscape"]
        app.launch()

        func slate(_ text: String) -> XCUIElement { app.buttons["Klapka, " + text] }
        let close = app.buttons["Zavřít lištu"]
        XCTAssertTrue(slate("vypnuto").waitForExistence(timeout: 40), "chybí tlačítko klapky")
        sleep(4) // otočení obrazovky a nastavení ukázky

        slate("vypnuto").tap()
        XCTAssertTrue(app.buttons["S klapkou"].waitForExistence(timeout: 3), "lišta se neotevřela")
        app.buttons["S klapkou"].tap()
        let more = app.buttons["Pokus, přidat"]
        XCTAssertTrue(more.waitForExistence(timeout: 3), "klapka se nezapnula")
        more.tap()
        close.tap()
        let second = slate("Scéna 1 · záběr 1 · pokus 2")
        XCTAssertTrue(second.waitForExistence(timeout: 3), "pokus se nezvedl")

        second.tap()
        let scene = app.buttons["Scéna 1"]
        XCTAssertTrue(scene.waitForExistence(timeout: 3), "chybí scéna")
        scene.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "scéna nejde napsat")
        field.typeText(XCUIKeyboardKey.delete.rawValue + "12A")
        app.alerts.buttons["Uložit"].tap()
        XCTAssertTrue(app.buttons["Scéna 12A"].waitForExistence(timeout: 3), "scéna se nezměnila")
        sleep(1) // klávesnice zajede
        photo("klapka")
        close.tap()
        let changed = slate("Scéna 12A · záběr 1 · pokus 1")
        XCTAssertTrue(changed.waitForExistence(timeout: 3), "nová scéna má začít prvním pokusem")

        // Simulátor sdílí i ostatní zkoušky, klapka proto skončí vypnutá.
        changed.tap()
        XCTAssertTrue(app.buttons["Bez klapky"].waitForExistence(timeout: 3))
        app.buttons["Bez klapky"].tap()
        close.tap()
        XCTAssertTrue(slate("vypnuto").waitForExistence(timeout: 3), "klapka nejde vypnout")
    }

    /// Vzhled živého náhledu: skupina, film, pomůcky a zpátky.
    func testLiveLook() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "portrait-look"]
        app.launch()

        let film = app.buttons["Kmotr"]
        XCTAssertTrue(film.waitForExistence(timeout: 40), "výběr vzhledu není vidět")
        app.buttons["Moderní filmy"].tap()
        let other = app.buttons["Matrix"]
        XCTAssertTrue(other.waitForExistence(timeout: 3), "skupina se nepřepnula")
        other.tap()
        sleep(2) // spočítá se tabulka
        photo("vzhled-nahled")
        app.buttons["Pomůcky"].tap()
        XCTAssertTrue(app.buttons["Histogram"].waitForExistence(timeout: 3), "pomůcky se neukázaly")
        app.buttons["Vzhled"].tap()
        XCTAssertTrue(other.waitForExistence(timeout: 3), "výběr vzhledu se nevrátil")
    }

    func testMicrophone() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "portrait"]
        app.launch()

        let settings = app.buttons["Nastavení"]
        XCTAssertTrue(settings.waitForExistence(timeout: 40))
        sleep(2)
        settings.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mikrofon'")).firstMatch
        XCTAssertTrue(app.navigationBars["Nastavení"].waitForExistence(timeout: 5))
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.navigationBars["Mikrofon"].waitForExistence(timeout: 5), "mikrofon se neotevřel")
        photo("mikrofon")
    }

    private func photo(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/rawlog-\(name).png"))
    }
}
