import XCTest

/// Značky ostření, nasazený anamorfot, EV zóny s bodovým měřením a kalibrace objektivu.
final class CameraToolsTests: XCTestCase {
    func testFocusMarks() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "landscape-focus"]
        app.launch()

        let first = app.buttons["Na A"]
        XCTAssertTrue(first.waitForExistence(timeout: 40), "lišta ostření se neotevřela")
        sleep(4) // otočení obrazovky a nastavení ukázky
        XCTAssertTrue(app.buttons["Na B"].exists, "chybí značka B")
        XCTAssertTrue(app.buttons["Okno"].exists, "pojmenovaná značka C nemá název")

        let empty = app.buttons["Uložit D"]
        XCTAssertTrue(empty.exists, "chybí prázdná značka D")
        empty.tap()
        XCTAssertTrue(app.buttons["Na D"].waitForExistence(timeout: 3), "značka D se neuložila")

        // Podržení otevře nabídku značky.
        app.buttons["Na D"].press(forDuration: 1.0)
        let rename = app.buttons["Přejmenovat"]
        XCTAssertTrue(rename.waitForExistence(timeout: 3), "nabídka značky se neotevřela")
        rename.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "název nejde napsat")
        field.typeText("Hrdina")
        app.alerts.buttons["Uložit"].tap()
        XCTAssertTrue(app.buttons["Hrdina"].waitForExistence(timeout: 3), "značka se nepřejmenovala")

        let sequence = app.buttons["Sekvence ostření"]
        XCTAssertTrue(sequence.exists, "chybí sekvence")
        sequence.tap()
        sequence.tap()
        sleep(1)
        photo("znacky-ostreni")

        // Se zavřenou lištou zůstane krok sekvence na obraze.
        app.buttons["Zavřít lištu"].tap()
        let onPicture = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sekvence ostření, další'")).firstMatch
        XCTAssertTrue(onPicture.waitForExistence(timeout: 3), "sekvence na obraze chybí")
        onPicture.tap()
    }

    func testAnamorphicPreview() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "landscape-anamorphic"]
        app.launch()

        let badge = app.staticTexts["Nasazený anamorfot 2×"]
        XCTAssertTrue(badge.waitForExistence(timeout: 40), "náhled neukazuje nasazený anamorfot")
        sleep(4)
        photo("anamorfot")

        app.buttons["Nastavení"].tap()
        XCTAssertTrue(app.navigationBars["Nastavení"].waitForExistence(timeout: 5))
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Nasazený anamorfot'")).firstMatch
        for _ in 0..<5 where !(picker.exists && picker.isHittable) { app.swipeUp() }
        XCTAssertTrue(picker.exists, "v nastavení chybí nasazený anamorfot")
    }

    func testZonesAndSpotMeter() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "landscape-zones"]
        app.launch()

        let legend = app.descendants(matching: .any)["Legenda EV zón"]
        XCTAssertTrue(legend.waitForExistence(timeout: 40), "chybí legenda EV zón")
        sleep(4)
        XCTAssertTrue(app.staticTexts["EV zóny"].exists, "chybí štítek EV zón")

        // Podržení prstu měří, údaj chvíli zůstane i po zvednutí.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).press(forDuration: 1.5)
        let spot = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Bodové měření'")).firstMatch
        XCTAssertTrue(spot.waitForExistence(timeout: 2), "bodové měření se neukázalo")
        photo("ev-zony")
        XCTAssertTrue(spot.waitForNonExistence(timeout: 5), "bodové měření nezmizelo")
    }

    func testLensCalibration() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "landscape-calibration"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Kalibrace objektivu"].waitForExistence(timeout: 40), "kalibrace se neotevřela")
        // Výsledek je pod postupem, na šířku je potřeba posunout.
        let result = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Ztmavení rohů'")).firstMatch
        let problem = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Plocha'")).firstMatch
        for _ in 0..<20 where !result.exists && !problem.exists {
            sleep(2)
            app.swipeUp()
        }
        XCTAssertFalse(problem.exists, "kalibrace ukázek odmítla plochu")
        XCTAssertTrue(result.exists, "kalibrace nedoběhla")
        photo("kalibrace")

        // Simulátor sdílí i ostatní zkoušky, kalibrace se proto smaže.
        let reset = app.buttons["Smazat kalibraci"]
        for _ in 0..<4 where !(reset.exists && reset.isHittable) { app.swipeUp() }
        reset.tap()
        XCTAssertTrue(reset.waitForNonExistence(timeout: 3), "kalibrace nejde smazat")
    }

    private func photo(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/rawlog-\(name).png"))
    }
}
