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

        for (now, next) in [("Bez filmu", "8mm"), ("8mm", "16mm"), ("16mm", "35mm"), ("35mm", "70mm"), ("70mm", "Bez filmu")] {
            app.buttons["Film, " + now].tap()
            XCTAssertTrue(app.buttons["Film, " + next].waitForExistence(timeout: 5), "film se nepřepnul na \(next)")
        }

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

    /// Přehrávač naležato: nabídka vzhledů se musí vejít a nesmí zakrýt horní tlačítka.
    func testPlayerLandscape() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "landscape-player", "-galleryLook", "Grandhotel Budapešť"]
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait }

        let export = app.buttons["Exportovat video"]
        XCTAssertTrue(export.waitForExistence(timeout: 60), "přehrávač se neotevřel")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/rawlog-sirka.png"))
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "obraz se neotočil")
        let look = app.buttons["Grandhotel Budapešť"], group = app.buttons["Moderní filmy"]
        XCTAssertTrue(look.isHittable && look.isSelected, "vybraný vzhled není vidět")
        XCTAssertTrue(export.isHittable && app.buttons["Zavřít"].isHittable, "chybí horní tlačítka")
        XCTAssertGreaterThan(group.frame.minY, export.frame.maxY, "nabídka zakrývá horní tlačítka")
        app.buttons["Skrýt vzhledy"].tap()
        XCTAssertTrue(look.waitForNonExistence(timeout: 3), "nabídka nejde zavřít")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/rawlog-sirka-bez.png"))
        app.buttons["Zobrazit vzhledy"].tap()
    }

    /// Celá cesta galerií: přehrát, přepnout vzhled, vyexportovat. Klipy tam nechal simulator.sh.
    func testPlayerAndExport() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "landscape-player"]
        app.launch()

        func any(_ start: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
        }
        let export = app.buttons["Exportovat video"]
        XCTAssertTrue(export.waitForExistence(timeout: 60), "přehrávač se neotevřel")
        app.buttons["Log"].tap()
        app.buttons["Rec.709"].tap()
        app.buttons["Moderní filmy"].tap()
        let matrix = app.buttons["Matrix"]
        XCTAssertTrue(matrix.waitForExistence(timeout: 5), "chybí filmové vzhledy")
        matrix.tap()
        XCTAssertTrue(matrix.isSelected, "vzhled se nevybral")
        // Přejetí po obrazu doleva přepne na další vzhled v pořadí.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.35))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)))
        let next = app.buttons["Blade Runner 2049"]
        XCTAssertTrue(next.waitForExistence(timeout: 5), "přejetí nepřepnulo vzhled")
        XCTAssertTrue(next.isSelected, "přejetí nepřepnulo vzhled")
        // Oblíbené: hvězdička přidá novou skupinu na začátek a zase ji odebere.
        app.buttons["Přidat k oblíbeným"].tap()
        XCTAssertTrue(app.buttons["Oblíbené"].waitForExistence(timeout: 5), "chybí skupina oblíbených")
        app.buttons["Odebrat z oblíbených"].tap()
        XCTAssertTrue(app.buttons["Oblíbené"].waitForNonExistence(timeout: 5), "oblíbené nejdou odebrat")
        let compare = app.buttons["Porovnat s obrazem bez vzhledu"]
        compare.tap()
        XCTAssertTrue(compare.isSelected, "porovnání se nezapnulo")
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/rawlog-porovnani.png"))
        compare.tap()
        app.buttons["Skrýt vzhledy"].tap()
        XCTAssertTrue(matrix.waitForNonExistence(timeout: 3), "nabídka vzhledů nejde zavřít")
        app.buttons["Zobrazit vzhledy"].tap()
        XCTAssertTrue(next.waitForExistence(timeout: 5), "nabídka vzhledů nejde otevřít")
        export.tap()
        XCTAssertTrue(app.buttons["1920"].waitForExistence(timeout: 20), "chybí nastavení exportu")
        app.buttons["16:9"].tap()
        app.buttons["1920"].tap()
        app.swipeUp()
        app.buttons["Exportovat"].tap()
        XCTAssertTrue(any("Hotovo ·").waitForExistence(timeout: 180), "export nedoběhl")
        app.swipeDown()
        app.buttons["Zavřít"].firstMatch.tap()
    }
}
