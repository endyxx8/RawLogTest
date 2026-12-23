import XCTest

/// Projekt se seznamem záběrů, klapka podle záběru a údaje o kameře v galerii.
final class ProductionTests: XCTestCase {
    func testShotList() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "portrait"]
        app.launch()

        func slate(_ text: String) -> XCUIElement { app.buttons["Klapka, " + text] }
        XCTAssertTrue(slate("vypnuto").waitForExistence(timeout: 40), "chybí tlačítko klapky")
        sleep(4) // ukázka nastaví kameru

        // Ze záznamu jsou to dvě klepnutí: klapka a seznam záběrů.
        slate("vypnuto").tap()
        let list = app.buttons["Seznam záběrů"]
        XCTAssertTrue(list.waitForExistence(timeout: 3), "v klapce chybí seznam záběrů")
        list.tap()
        // Otevře se naposledy použitý projekt, nový se zakládá v přehledu.
        let back = app.navigationBars.buttons["Projekty"]
        if back.waitForExistence(timeout: 3) { back.tap() }
        let add = app.buttons["Nový projekt"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), "chybí přehled projektů")
        add.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5), "projekt nejde pojmenovat")
        name.typeText("Film A")
        app.alerts.buttons["Uložit"].tap()

        let field = app.textFields["Nový záběr"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "projekt se neotevřel")
        field.tap()
        field.typeText("12A/3 celek, Petr vchazi\n")
        XCTAssertTrue(app.buttons["Točit záběr 12A/3"].waitForExistence(timeout: 3), "záběr se nepřidal")
        if !field.hasFocus { field.tap() }
        field.typeText("detail ruky\n")
        XCTAssertTrue(app.buttons["Točit záběr 12A/4"].waitForExistence(timeout: 3), "druhý záběr nemá další číslo")
        photo("projekt")

        app.buttons["Točit záběr 12A/3"].tap()
        let close = app.buttons["Zavřít lištu"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "seznam se nezavřel")
        close.tap()
        XCTAssertTrue(slate("Scéna 12A · záběr 3 · pokus 1").waitForExistence(timeout: 3), "klapka se nenastavila")
        XCTAssertTrue(app.buttons["Záběr 12A/3, Celek, Petr vchazi"].exists, "nad obrazem chybí záběr")

        app.buttons["Další záběr"].tap()
        XCTAssertTrue(slate("Scéna 12A · záběr 4 · pokus 1").waitForExistence(timeout: 3), "další záběr nefunguje")
        let strip = app.buttons["Záběr 12A/4, Detail, detail ruky"]
        XCTAssertTrue(strip.exists, "lišta neukazuje další záběr")

        app.buttons["Spustit záznam"].tap()
        XCTAssertTrue(app.buttons["Zastavit záznam"].waitForExistence(timeout: 5), "záznam nezačal")
        sleep(4)
        app.buttons["Zastavit záznam"].tap()
        expectation(for: NSPredicate(format: "value == %@", "1 pokus"), evaluatedWith: strip)
        waitForExpectations(timeout: 40)
        XCTAssertTrue(slate("Scéna 12A · záběr 4 · pokus 2").waitForExistence(timeout: 5), "pokus se nezvedl")
        photo("zaber-nahled")

        strip.tap()
        let done = app.buttons["Hotovo, záběr 12A/4"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), "lišta neotevřela seznam")
        done.tap()
        XCTAssertTrue(done.isSelected, "záběr se neoznačil jako hotový")
        XCTAssertTrue(app.staticTexts["1 z 2 hotovo"].exists, "chybí počet hotových")
        photo("zabery")

        // Simulátor sdílí i ostatní zkoušky, projekt proto zase zmizí.
        app.navigationBars.buttons["Projekty"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Film A'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), "chybí projekt v přehledu")
        row.swipeLeft()
        app.buttons["Smazat"].firstMatch.tap()
        app.buttons["Smazat projekt"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 3), "projekt nejde smazat")
        app.navigationBars["Projekty"].buttons["Hotovo"].tap()
        XCTAssertTrue(app.buttons["Záběr 12A/4, Detail, detail ruky"].waitForNonExistence(timeout: 3),
                      "lišta zůstala po smazaném projektu")
    }

    /// Údaje o kameře a zpráva od kamery. Klipy tam nechal simulator.sh.
    func testCameraFacts() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "portrait-library"]
        app.launch()

        let cell = app.cells.firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 40), "galerie je prázdná")
        sleep(2)
        cell.press(forDuration: 1.2)
        let facts = app.buttons["Údaje o kameře"]
        XCTAssertTrue(facts.waitForExistence(timeout: 5), "v nabídce klipu chybí údaje o kameře")
        facts.tap()
        let bar = app.navigationBars["Údaje o kameře"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "údaje se neotevřely")
        XCTAssertTrue(app.staticTexts["Snímky za sekundu"].waitForExistence(timeout: 5), "chybí snímková frekvence")
        photo("udaje-o-kamere")
        bar.buttons["Hotovo"].tap()

        app.buttons["Zpráva od kamery"].tap()
        let report = app.navigationBars["Zpráva od kamery"]
        XCTAssertTrue(report.waitForExistence(timeout: 5), "zpráva se neotevřela")
        sleep(1)
        photo("zprava-od-kamery")
        report.buttons["Hotovo"].tap()
    }

    private func photo(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/rawlog-\(name).png"))
    }
}
