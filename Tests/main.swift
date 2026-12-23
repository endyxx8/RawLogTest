import CoreGraphics
import Foundation
import simd

// Spouští se při sestavení v cloudu, seznam souborů je v .github/workflows/build.yml

var failures = 0
func check(_ name: String, _ ok: Bool) {
    print(ok ? "OK    \(name)" : "CHYBA \(name)")
    if !ok { failures += 1 }
}
func close(_ a: Double, _ b: Double, _ tolerance: Double) -> Bool { abs(a - b) <= tolerance }

// Referenční hodnota z knihovny colour-science
check("18% šedá", close(ColorScience.encodeAppleLog(0.18), 0.48827245852686763, 1e-6))
check("křivka navazuje", close(ColorScience.encodeAppleLog(0.01), ColorScience.encodeAppleLog(0.0099999), 1e-4))

// Publikovaná matice Apple Gamut -> XYZ
let expected = simd_double3x3(rows: [
    SIMD3(0.6514914802, 0.2215531133, 0.0774113336),
    SIMD3(0.2704812904, 0.8160372589, -0.0865185493),
    SIMD3(-0.0233638324, -0.0350875971, 1.1475091803),
])
let difference = ColorScience.rgbToXYZ(.appleLog2) - expected
let worst = [difference.columns.0, difference.columns.1, difference.columns.2].map { simd_reduce_max(simd_abs($0)) }.max()!
check("Apple Gamut -> XYZ", worst < 1e-3)

// Umělá kamera pod denním světlem i pod žárovkou
let camera = simd_double3x3(rows: [
    SIMD3(0.95, -0.35, -0.08), SIMD3(-0.45, 1.35, 0.12), SIMD3(-0.08, 0.22, 0.55),
])
for (name, white) in [("denní světlo", SIMD2(0.3127, 0.3290)), ("žárovka", SIMD2(0.4476, 0.4074))] {
    var info = RawColorInfo()
    info.colorMatrix1 = camera
    info.colorMatrix2 = camera
    let response = camera * ColorScience.xyToXYZ(white)
    info.neutral = response / response.y
    for target in LogTarget.allCases {
        guard let m = ColorScience.cameraToTarget(info, target: target),
              let solved = ColorScience.solveWhite(info) else {
            check("\(name), \(target.rawValue)", false)
            continue
        }
        let grey = m * SIMD3(1, 1, 1)
        check("\(name), \(target.rawValue): šedá zůstane šedá",
              close(grey.x, 1, 1e-9) && close(grey.y, 1, 1e-9) && close(grey.z, 1, 1e-9))
        check("\(name), \(target.rawValue): nalezený bílý bod",
              close(solved.xy.x, white.x, 1e-4) && close(solved.xy.y, white.y, 1e-4))
    }
}

// Vzhledy pro galerii proti nezávislému výpočtu
for (name, second, input, output) in filmLookReference {
    guard let look = FilmLook.named(name) else {
        check("vzhled \(name)", false)
        continue
    }
    let code = SIMD3(input.0, input.1, input.2)
    let linear = SIMD3(ColorScience.decodeAppleLog(code.x), ColorScience.decodeAppleLog(code.y), ColorScience.decodeAppleLog(code.z))
    let color = look.color(ColorScience.toRec709(second ? .appleLog2 : .appleLog) * linear)
    check("vzhled \(name)", close(color.x, output.0, 2e-3) && close(color.y, output.1, 2e-3) && close(color.z, output.2, 2e-3))
}
check("každý vzhled má kontrolu a jiný název", Set(filmLookReference.map { $0.0 }).count == FilmLook.all.count
      && Set(FilmLook.all.map(\.name)).count == FilmLook.all.count)

// Šedá karta: z barvy, jakou kamera vidí, musí vyjít teplota a odstín, které ji zneutralizují
var cardInfo = RawColorInfo()
cardInfo.colorMatrix1 = camera
cardInfo.colorMatrix2 = camera
cardInfo.baselineExposure = 1
for (kelvin, tint) in [(2800.0, 0.0), (4300.0, 12.0), (5600.0, -20.0), (9000.0, 30.0)] {
    guard let neutral = ColorScience.neutral(kelvin: kelvin, tint: tint, info: cardInfo) else {
        check("šedá karta \(Int(kelvin)) K", false)
        continue
    }
    var reading = GreyCard.reading(blocks: Array(repeating: neutral * 0.045, count: 36), clipped: 0)
    reading.info = cardInfo
    reading.iso = 100
    reading.seconds = 1.0 / 48
    let found = GreyCard.white(reading)
    check("šedá karta \(Int(kelvin)) K: bílá", close(found?.kelvin ?? 0, kelvin, 1) && close(found?.tint ?? 999, tint, 0.1))
    check("šedá karta \(Int(kelvin)) K: je použitelná", GreyCard.problem(reading) == nil)
    // 0,045 * 2 = 0,09, tedy clona pod 18 %. Poloviční čas závěrky znamená další dvojnásobek ISO.
    check("šedá karta \(Int(kelvin)) K: ISO", close(GreyCard.iso(reading, seconds: 1.0 / 48), 200, 1e-6)
          && close(GreyCard.iso(reading, seconds: 1.0 / 96), 400, 1e-6) && close(reading.stopsOver, -1, 1e-9))
}
let cardBlock = SIMD3<Double>(0.05, 0.09, 0.06)
func cardProblem(_ blocks: [SIMD3<Double>], _ clipped: Double = 0) -> Bool {
    GreyCard.problem(GreyCard.reading(blocks: blocks, clipped: clipped)) != nil
}
check("šedá karta: přepal, tma a nejednotná plocha se odmítnou",
      !cardProblem([cardBlock, cardBlock * 1.1]) && cardProblem([cardBlock, cardBlock], 0.02)
      && cardProblem([cardBlock * 0.01, cardBlock * 0.01]) && cardProblem([cardBlock, cardBlock * 1.6])
      && cardProblem([cardBlock, SIMD3<Double>(0.07, 0.09, 0.06)]))
var firstFrame = GreyCard.reading(blocks: [cardBlock], clipped: 0)
firstFrame.iso = 100
firstFrame.seconds = 0.02
var nextFrame = GreyCard.reading(blocks: [cardBlock * 2], clipped: 0)
nextFrame.iso = 200
nextFrame.seconds = 0.02
check("šedá karta: průměr snímků s různou expozicí",
      close(GreyCard.average([firstFrame, nextFrame])?.mean.y ?? 0, 0.18, 1e-9))

// Grafy: bod v políčku se musí objevit na správném místě obrázku
func litPixel(_ kind: ScopeKind, _ cell: Int) -> (x: Int, y: Int)? {
    var bins = [UInt32](repeating: 0, count: ScopeMath.cells)
    bins[cell] = 1000
    let pixels = ScopeMath.pixels(kind, bins: bins, samples: 1000)
    let size = ScopeMath.size(kind)
    guard pixels.count == size.width * size.height * 4 else { return nil }
    let lit = (0..<(size.width * size.height)).filter { pixels[$0 * 4 + 3] > 0 }
    guard lit.count == 1, let one = lit.first else { return nil }
    return (one % size.width, one / size.width)
}
let dark = litPixel(.waveform, 5), bright = litPixel(.parade, (ScopeMath.levels - 1) * ScopeMath.columns + 100)
check("waveform: černá je dole", dark?.x == 5 && dark?.y == ScopeMath.levels - 1)
check("parade: bílá je nahoře", bright?.x == 100 && bright?.y == 0)
let reddish = litPixel(.vectorscope, (ScopeMath.side - 1) * ScopeMath.side + 70)
check("vektorskop: červená je nahoře", reddish?.x == 70 && reddish?.y == 0)
check("waveform: čáry", close(ScopeMath.grey, 0.488, 1e-3) && close(ScopeMath.black, 0.1505, 1e-3))
let greyPlace = ScopeMath.chroma(SIMD3<Double>(repeating: 0.5))
check("vektorskop: šedá uprostřed a terčíky uvnitř", simd_length(greyPlace) < 1e-9
      && ScopeMath.targets.allSatisfy { simd_length(ScopeMath.chroma($0 * 0.75)) < 1 })
// Světlá pleť převedená do Rec.709, odpovídá poli 7 v ukázkové scéně
let skin = ScopeMath.chroma(SIMD3<Double>(0.645, 0.490, 0.401))
check("vektorskop: pleť leží u své čáry", close(atan2(skin.y, skin.x) * 180 / Double.pi, ScopeMath.skinAngle, 8))

// Časový kód: denní čas na číslo snímku a zpět, bez vynechávání čísel
for base in [24, 25, 30] {
    let noon = TimecodeMath.frame(secondsOfDay: 12 * 3600 + 34 * 60 + 56 + 0.5, base: base)
    check("časový kód \(base): poledne", TimecodeMath.text(frame: noon, base: base) == "12:34:56:\(String(format: "%02d", base / 2))")
    check("časový kód \(base): text a zpět", TimecodeMath.frame(text: TimecodeMath.text(frame: noon, base: base), base: base) == noon)
    let late = TimecodeMath.frame(text: "23:59:59:\(base - 1)", base: base) ?? -1
    check("časový kód \(base): po půlnoci znovu od nuly", TimecodeMath.sample(second: 1, start: late, base: base).frame == base - 1
          && TimecodeMath.sample(second: 1, start: late, base: base).index == base)
}
check("časový kód: 23,976 počítá 24 čísel za vteřinu", TimecodeMath.frame(secondsOfDay: 1, base: 24) == 24)
check("časový kód: neplatný text", TimecodeMath.frame(text: "10:00:00:25", base: 25) == nil
      && TimecodeMath.frame(text: "10:00:00", base: 25) == nil)
check("časový kód: bajty od nejvyššího", TimecodeMath.bytes(frame: 0x01020304) == [1, 2, 3, 4]
      && TimecodeMath.frame(bytes: TimecodeMath.bytes(frame: 2_073_599)) == 2_073_599)

// Seznam záběrů z textu
let pasted = ShotParser.parse("""
    Scéna 12A
    - celek, Petr vchází
    12A/3 polodetail: Petr si sedá
    detail ruky na klice

    Scéna 4, záběr 7 – PD, Jana telefonuje
    13B-2 VC
    8-10 lidí v baru
    2) Velký detail, oči
    """)
let parsedText = pasted.map { "\($0.label) \($0.size?.rawValue ?? "-") \($0.text)" }
check("záběry: počet", pasted.count == 7)
check("záběry: rozpoznané řádky", parsedText == [
    "12A/1 C Petr vchází", "12A/3 PD Petr si sedá", "12A/4 D detail ruky na klice", "4/7 PD Jana telefonuje",
    "13B/2 VC ", "13B/3 - 8-10 lidí v baru", "13B/2 VD oči",
])
let continued = ShotParser.parse("Petr odchází", after: pasted)
check("záběry: číslování pokračuje", continued.first?.label == "13B/4" && continued.first?.size == nil)
var project = FilmProject(name: "Zkouška", shots: pasted)
project.shots[0].done = true
project.shots[2].done = true
check("záběry: hotovo a další", project.progress == "2 z 7 hotovo" && project.next(after: pasted[1].id)?.id == pasted[3].id
      && project.next(after: pasted[6].id)?.id == pasted[1].id)

// Údaje o kameře a tabulka pro DaVinci
var facts = CameraFacts()
facts.fps = "23.976"
facts.add(iso: 100)
facts.add(iso: 400)
facts.add(shutter: 0.5 * 1001 / 24000)
facts.add(kelvin: 5604)
facts.add(kelvin: 5596)
facts.focal35 = 24
check("kamera: rozsah ISO", facts.isoText == "100–400" && facts.davinci["ISO"] == "100-400")
check("kamera: závěrka", facts.shutterText == "180° (1/48)" && facts.davinci["Shutter Angle"] == "180"
      && facts.davinci["Shutter Speed"] == "1/48")
check("kamera: bílá", facts.whiteText == "5600 K" && facts.davinci["White Point (Kelvin)"] == "5600")
let sheet = MetadataTable.csv(fixed: ["File Name"], optional: ["ISO", "Lens Type"],
                              rows: [["File Name": "a.mov", "ISO": "100"], ["File Name": "b, c.mov"]])
check("tabulka: prázdný sloupec chybí", sheet == "\u{FEFF}File Name,ISO\r\na.mov,100\r\n\"b, c.mov\",\r\n")

// Zpráva od kamery: projekt, scéna podle čísla, záběr a pokus
var reportFacts = CameraFacts()
reportFacts.fps = "25"
reportFacts.add(iso: 200)
let report = CameraReport.lines([
    ReportClip(name: "b.mov", project: "Film", scene: "10", shot: 1, take: 2),
    ReportClip(name: "a.mov", project: "Film", scene: "2", shot: 1, take: 1, good: true, facts: reportFacts),
    ReportClip(name: "c.mov"),
], title: "Film", date: Date(timeIntervalSince1970: 0), zone: TimeZone(identifier: "UTC")!)
check("zpráva od kamery: pořadí", report.map { $0.text } == [
    "Zpráva od kamery: Film", "1. 1. 1970 0:00:00, klipů: 3", "Projekt Film", "Scéna 2", "Záběr 1",
    "Pokus 1 · dobrý · a.mov", "ISO 200 · 25 fps", "Scéna 10", "Záběr 1", "Pokus 2 · b.mov",
    "Bez projektu", "Bez klapky", "Klip · c.mov",
])
check("pokusy česky", [0, 1, 3, 5].map { Shot.takesText($0) } == ["Zatím bez pokusu", "1 pokus", "3 pokusy", "5 pokusů"])
// Gyroskop: hlavička pro Gyroflow, řádky v celých číslech a spojení se zrychlením
let gyroHeader = GyroHeader(id: "iPhone16,1", app: "RawLog 3.0", videoFile: "RawLog_2026-12-20_01-34-07_AppleLog2.mov",
                            lens: "13mm 0.5× ultra, wide", start: Date(timeIntervalSince1970: 1_800_000_000),
                            readoutMilliseconds: nil)
let headerText = GyroLog.header(gyroHeader)
let headerLines = headerText.split(separator: "\n").map(String.init)
check("gcsv: hlavička se vejde do 500 bajtů ASCII", headerText.utf8.count < 500 && headerText.allSatisfy { $0.isASCII })
check("gcsv: začátek, osy a sloupce", headerLines.first == "GYROFLOW IMU LOG" && headerLines.contains("version,1.3")
      && headerLines.contains("orientation,XYZ") && headerLines.last == "t,gx,gy,gz,ax,ay,az"
      && headerLines.contains("tscale,0.000001") && headerLines.contains("gscale,0.000010"))
check("gcsv: každý údaj hlavičky má právě dvě pole", headerLines.dropFirst().dropLast().allSatisfy {
    $0.split(separator: ",", omittingEmptySubsequences: false).count == 2 })
check("gcsv: objektiv bez čárky a ×", headerLines.contains("lens_info,13mm 0.5x ultra_ wide")
      && !headerText.contains("frame_readout_time"))
var withReadout = gyroHeader
withReadout.readoutMilliseconds = 15.5
check("gcsv: doba vyčtení, když je známá", GyroLog.header(withReadout).contains("frame_readout_time,15.500\nframe_readout_direction,0"))
let oneRow = GyroLog.row(MotionSample(time: 0.0123456, rotation: SIMD3(0.1, -0.2, 0.00001), acceleration: SIMD3(1, 0, -0.5)))
check("gcsv: řádek", oneRow == "12346,10000,-20000,1,10000,0,-5000\n")
let merged = GyroLog.merge(gyro: [(time: 9.995, value: SIMD3<Double>(1, 0, 0)), (time: 10.005, value: SIMD3<Double>(0, 1, 0))],
                           accel: [(time: 9.99, value: SIMD3<Double>(-1, 0, 0)), (time: 10.01, value: SIMD3<Double>(-1, 0.2, 0))],
                           start: 10)
let mergedTimes = merged.map { $0.time }
check("gcsv: čas od prvního snímku", mergedTimes.count == 2 && close(mergedTimes[0], -0.005, 1e-12)
      && close(mergedTimes[1], 0.005, 1e-12))
let mergedAccel: [SIMD3<Double>] = merged.map { $0.acceleration }
check("gcsv: zrychlení dopočítané a otočené", mergedAccel.count == 2 && close(mergedAccel[0].x, 1, 1e-12)
      && close(mergedAccel[0].y, -0.05, 1e-12) && close(mergedAccel[1].y, -0.15, 1e-12))
check("gcsv: gyroskop beze změny", merged.count == 2 && merged[1].rotation == SIMD3<Double>(0, 1, 0))
check("gcsv: rezerva před a po klipu", GyroLog.keeps(9.8, start: 10, end: nil) && !GyroLog.keeps(9.6, start: 10, end: nil)
      && GyroLog.keeps(20.2, start: 10, end: 20) && !GyroLog.keeps(20.4, start: 10, end: 20))
check("gcsv: soubor vedle klipu", GyroLog.file(for: URL(fileURLWithPath: "/tmp/a/RawLog_1.mov")).path == "/tmp/a/RawLog_1.gcsv")

// Nasazený anamorfot: poměr pixelu v celých číslech a narovnaný náhled
let aspects = AnamorphicSqueeze.allCases.map { "\($0.pixelAspect.horizontal):\($0.pixelAspect.vertical)" }
check("anamorfot: poměry pixelu", aspects == ["1:1", "4:3", "3:2", "31:20", "8:5", "9:5", "2:1"])
for squeeze in AnamorphicSqueeze.allCases.dropFirst() {
    let text = squeeze.rawValue.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "×", with: "")
    let named = Double(text) ?? 0
    check("anamorfot: \(squeeze.rawValue) odpovídá názvu", abs(squeeze.factor - named) < 0.005)
}
let squeezed = AnamorphicSqueeze.x200.unsqueezed(width: 4032, height: 3024)
check("anamorfot: narovnaný rozměr", squeezed.width == 8064 && squeezed.height == 3024
      && AnamorphicSqueeze.x133.unsqueezed(width: 3840, height: 2160).width == 5120)
let wideRatio = AnamorphicSqueeze.x200.shownRatio(width: 3840, height: 2160, upright: false)
let tallRatio = AnamorphicSqueeze.x200.shownRatio(width: 3840, height: 2160, upright: true)
check("anamorfot: náhled naležato a na výšku", close(wideRatio, 7680.0 / 2160, 1e-12) && close(tallRatio, 2160.0 / 7680, 1e-12)
      && close(AnamorphicSqueeze.off.shownRatio(width: 4032, height: 3024, upright: true), 0.75, 1e-12))

// Značky ostření: průběh přejezdu a sekvence
for easing in FocusEasing.allCases {
    check("ostření: \(easing.rawValue) začne a skončí přesně", easing.value(0) == 0 && easing.value(1) == 1
          && easing.value(-1) == 0 && easing.value(2) == 1)
    let steps = stride(from: 0.0, through: 1.0, by: 0.05).map { easing.value($0) }
    check("ostření: \(easing.rawValue) jede jen jedním směrem", zip(steps, steps.dropFirst()).allSatisfy { $0.0 <= $0.1 })
}
check("ostření: rychlý konec dojíždí rychleji", FocusEasing.fastEnd.value(0.5) < FocusEasing.linear.value(0.5)
      && FocusEasing.fastEnd.value(0.95) - FocusEasing.fastEnd.value(0.9) > FocusEasing.smooth.value(0.95) - FocusEasing.smooth.value(0.9))
var styles: [FocusMark: FocusStyle] = [:]
styles[.c] = FocusStyle(name: "Okno", seconds: nil, easing: nil, inSequence: false)
let chosen = FocusSequence.marks(saved: [.e, .a, .c, .d], styles: styles)
check("ostření: sekvence v pořadí bez vyřazených", chosen == [.a, .d, .e])
check("ostření: sekvence krok za krokem", FocusSequence.next(after: nil, in: chosen) == .a
      && FocusSequence.next(after: .a, in: chosen) == .d && FocusSequence.next(after: .e, in: chosen) == .a)
check("ostření: sekvence pokračuje i od vyřazené značky", FocusSequence.next(after: .c, in: chosen) == .d
      && FocusSequence.next(after: .b, in: []) == nil)
check("ostření: název značky", FocusStyle(name: " Okno ").title(.c) == "C Okno" && FocusStyle().title(.b) == "B")

// Kalibrace objektivu: bílá zeď s přechodem světla, osou mimo střed, šumem a jednou skvrnou
var seed: UInt64 = 12345
func gaussian() -> Double {
    func uniform() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return (Double(seed >> 11) + 0.5) / Double(UInt64(1) << 53)
    }
    return (-2 * log(uniform())).squareRoot() * cos(2 * Double.pi * uniform())
}
let truthFalloff = LensFalloff(red: SIMD3(4.2, -3.4, 1.3), green: LensFalloff.curve, blue: SIMD3(3.5, -2.9, 1.1),
                               center: SIMD2(0.03, -0.02))
func wallGrid(noise: Double, level: Double = 0.3, spot: Bool = true) -> FalloffGrid {
    var grid = FalloffGrid(columns: 48, rows: 36, width: 4032, height: 3024, values: [], clipped: 0)
    for row in 0..<grid.rows {
        for column in 0..<grid.columns {
            let p = grid.place(column, row)
            let d = p - truthFalloff.center
            let dark = truthFalloff.ev(r2: d.x * d.x + d.y * d.y)
            let light = log2(level) + 0.15 * p.x - 0.10 * p.y
            var v = SIMD3<Double>()
            for c in 0..<3 { v[c] = exp2(light - dark[c] + noise * gaussian()) }
            if spot && row == 10 && column == 30 { v *= 0.7 } // skvrna na zdi
            grid.values.append(v)
        }
    }
    return grid
}
let fitted = FalloffFit.fit(wallGrid(noise: 0.004), frames: 20)
check("kalibrace: hladká zeď projde", fitted.problem == nil && fitted.falloff != nil)
if let found = fitted.falloff {
    check("kalibrace: osa mimo střed", simd_length(found.center - truthFalloff.center) < 0.01)
    var worst = 0.0
    let grid = wallGrid(noise: 0, spot: false)
    for row in 0..<grid.rows {
        for column in 0..<grid.columns {
            let p = grid.place(column, row)
            let a = p - found.center, b = p - truthFalloff.center
            let e = found.ev(r2: simd_dot(a, a)) - truthFalloff.ev(r2: simd_dot(b, b))
            worst = max(worst, simd_reduce_max(simd_abs(e)))
        }
    }
    check("kalibrace: oprava sedí do 0,02 EV v každém místě a barvě (\(worst))", worst < 0.02)
    check("kalibrace: přechod světla se zahodí", close(fitted.lighting, 2 * (0.15 * 0.15 + 0.10 * 0.10).squareRoot(), 0.02))
    check("kalibrace: rohy před a po", fitted.cornerBefore > 1.5 && abs(fitted.cornerAfter) < 0.01
          && fitted.colorBefore.x < -0.1 && fitted.colorBefore.y > 0.1 && abs(fitted.colorAfter.x) < 0.01)
}
var clippedWall = wallGrid(noise: 0.004)
clippedWall.clipped = 0.01
check("kalibrace: přepálená plocha", FalloffFit.fit(clippedWall, frames: 20).problem == FalloffFit.tooBright)
check("kalibrace: tmavá plocha", FalloffFit.fit(wallGrid(noise: 0.004, level: 0.01), frames: 20).problem == FalloffFit.tooDark)
check("kalibrace: hrubá plocha", FalloffFit.fit(wallGrid(noise: 0.08), frames: 20).problem == FalloffFit.notSmooth)
var brighterWall = wallGrid(noise: 0, spot: false)
brighterWall.values = brighterWall.values.map { $0 * 1.3 }
let plainWall = wallGrid(noise: 0, spot: false)
if let twice = FalloffGrid.average([plainWall, brighterWall]) {
    let ratio = twice.values[100].y / twice.values[900].y, wanted = plainWall.values[100].y / plainWall.values[900].y
    check("kalibrace: průměr snímků s cuknutím expozice", abs(ratio - wanted) < 1e-9)
} else {
    check("kalibrace: průměr snímků", false)
}

// EV zóny a bodové měření
check("zóny: třináct barev, uprostřed šedá", ExposureZones.palette.count == 13
      && ExposureZones.color(0) == SIMD3<Double>(0.50, 0.50, 0.50))
check("zóny: hranice po půl clony", ExposureZones.zone(luminance: 0.18, exposure: 0.18, clip: 4) == 0
      && ExposureZones.zone(luminance: 0.18 * exp2(2.4), exposure: 0.1, clip: 4) == 2
      && ExposureZones.zone(luminance: 0.18 * exp2(2.6), exposure: 0.1, clip: 4) == 3
      && ExposureZones.zone(luminance: 0.18 * exp2(-2.6), exposure: 0.01, clip: 4) == -3)
check("zóny: krajní a přepal", ExposureZones.zone(luminance: 1e-6, exposure: 0, clip: 4) == -6
      && ExposureZones.zone(luminance: 30, exposure: 3, clip: 4) == 6
      && ExposureZones.zone(luminance: 3, exposure: 3.9, clip: 4) == nil
      && ExposureZones.color(nil) == ExposureZones.clipped)
// Barvy v shaderu se musí shodovat s legendou.
if let shader = try? String(contentsOfFile: "App/Pipeline/Shaders.metal", encoding: .utf8),
   let opening = shader.range(of: "zonePalette[13] = {"),
   let end = shader.range(of: "};", range: opening.upperBound..<shader.endIndex) {
    let numbers = shader[opening.upperBound..<end.lowerBound]
        .replacingOccurrences(of: "float3(", with: " ").replacingOccurrences(of: ")", with: " ")
        .replacingOccurrences(of: "f", with: " ").split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" || $0 == "\r" })
        .compactMap { Double($0) }
    let swiftNumbers = ExposureZones.palette.flatMap { [$0.x, $0.y, $0.z] }
    check("zóny: shader a legenda mají stejné barvy", numbers == swiftNumbers)
} else {
    check("zóny: paleta v Shaders.metal", false)
}
let greyCode = 0.69336945 + 0.08550479 * log2(0.18 + 0.00964052)
check("bodové měření: Apple Log zpět", close(ExposureZones.appleLogInverse(greyCode), 0.18, 1e-9))
let greySpot = ExposureZones.spot([SIMD4<Double>](repeating: SIMD4(greyCode, greyCode, greyCode, 1), count: 81),
                                  clip: 0.18 * 8)
check("bodové měření: šedá", greySpot.map { close($0.fromGrey, 0, 1e-6) && close($0.toClip, 3, 1e-6) } ?? false)
let cornerSpot = ExposureZones.spot([SIMD4(greyCode, greyCode, greyCode, 0.5)], clip: 0.18 * 8)
check("bodové měření: zesvětlený roh má víc rezervy", cornerSpot.map { close($0.toClip, 4, 1e-6) } ?? false)
check("bodové měření: text", SpotReading(fromGrey: 1.26, toClip: 2.44).text == "+1,3 EV od šedé · 2,4 EV do přepalu"
      && SpotReading(fromGrey: 4, toClip: 0).text == "+4,0 EV od šedé · přepal")

// Napodobený objektiv: rozdělení na vrstvy podle hloubky
func lensScene(leaf: Bool) -> Plane {
    var z = Plane(260, 196)
    for y in 0..<196 {
        for x in 0..<260 {
            z[x, y] = 0.5 + 0.3 * Float(y) / 196 // podlaha a zeď, plynulý svah
            let u = Float(x - 130) / 45, v = Float(y - 130) / 80
            if u * u + v * v < 1 { z[x, y] = 3 }
            if leaf, (30..<60).contains(x), (20..<70).contains(y) { z[x, y] = 9 }
            if leaf, (100..<115).contains(x), (110..<150).contains(y) { z[x, y] = 9 }
        }
    }
    return z
}
let onePerson = LensSplit(depth: lensScene(leaf: false), focus: 3, far: 0.5, side: .both)
check("objektiv: osoba je zvlášť", onePerson.front != nil && onePerson.overlay == nil)
if let layer = onePerson.front {
    check("objektiv: uvnitř jistě, daleko jistě ne, u hrany nejisté", layer.trimap[130, 140] == 1
          && layer.trimap[10, 10] == 0 && layer.trimap[130, 50] == 0.5)
    check("objektiv: osoba je ostrá i za svým okrajem", abs(layer.radius[130, 140]) < 0.01 && abs(layer.radius[80, 130]) < 0.05)
    check("objektiv: pozadí je rozmazané i pod osobou", onePerson.back[130, 140] > 0.8 && onePerson.back[10, 10] > 0.8)
}
let withLeaf = LensSplit(depth: lensScene(leaf: true), focus: 3, far: 0.5, side: .both)
check("objektiv: list před osobou se oddělí", withLeaf.overlay.map { $0.trimap[107, 130] == 0.5 || $0.trimap[107, 130] == 1 } ?? false)
check("objektiv: list je rozmazaný dopředu", withLeaf.overlay.map { $0.radius[107, 130] < -1 } ?? false)
let headBox = LensHead.box([CGRect(x: 0.02, y: 0.3, width: 0.1, height: 0.13), CGRect(x: 0.7, y: 0.3, width: 0.1, height: 0.13)],
                           near: CGPoint(x: 0.1, y: 0.4), wide: true, width: 2016, height: 1512)
check("objektiv: výřez hlavy drží poměr stran a zůstane v obraze", headBox.map {
    $0.x == 0 && $0.y > 0 && $0.x + $0.z <= 1 && $0.y + $0.w <= 1 && abs($0.z * 2016 / ($0.w * 1512) - 4.0 / 3) < 0.001
} ?? false)
let faraway = LensHead.hair([CGRect(x: 0.5, y: 0.3, width: 0.03, height: 0.05)], near: CGPoint(x: 0.51, y: 0.32), shape: 16.0 / 9)
let closeUp = LensHead.hair([CGRect(x: 0.4, y: 0.3, width: 0.16, height: 0.3)], near: CGPoint(x: 0.48, y: 0.45), shape: 16.0 / 9)
check("objektiv: pás pro vlasy podle obličeje", abs(faraway - 0.06) < 1e-6 && abs(closeUp - 0.148) < 0.001
      && LensHead.hair([], near: .zero, shape: 1.5) == LensHead.usualHair)
check("objektiv: velký obličej se nevyřezává", LensHead.box([CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.4)], near: .zero,
                                                            wide: true, width: 2016, height: 1512) == nil)
let onlyBack = LensSplit(depth: lensScene(leaf: true), focus: 3, far: 0.5, side: .back)
check("objektiv: jen pozadí nechá popředí ostré", onlyBack.overlay == nil && (onlyBack.front?.radius.values.allSatisfy { $0 > -0.001 } ?? false))
// Ostření do dálky bez obličeje: dálka zůstane ostrá, rozmaže se jen to blízko.
for (name, focus) in [("nekonečno", 0.05), ("dálka", 0.3), ("střed", 2.0), ("blízko", 6.0)] {
    let near = 6.0, far = 0.0
    let metres = FocusScale(scale: FocusScale.usual(near: near, far: far), span: FocusScale.span(focus: focus, near: near, far: far))
    func radius(_ z: Double) -> Double {
        LensOptics.infinityRadius(focal: 26, aperture: 1.8, distance: metres.unitDistance, format: .fullFrame, width: 1920) * 50 / 26 * (focus - z) / metres.span
    }
    let exact = LensOptics.infinityRadius(focal: 26, aperture: 1.8, distance: metres.scale / focus, format: .fullFrame, width: 1920) * 50 / 26
    print("ostření \(name): nekonečno \(radius(0)) px, přesně \(exact) px, nejbližší \(radius(6)) px")
    check("objektiv: \(name) sedí s optikou", abs(radius(0) - exact) < max(0.12 * exact, 0.3))
}
let flatWall = LensSplit(depth: Plane(260, 196, fill: 1), focus: 1, far: 0.2, side: .both)
check("objektiv: rovná zeď se nedělí", flatWall.front == nil && flatWall.overlay == nil && abs(flatWall.back[5, 5]) < 0.01)
let steady = DepthScale.fit((0..<400).map { Float($0) / 100 }, to: (0..<400).map { $0 % 40 == 0 ? 9 : Float($0) / 100 * 1.03 + 0.05 })
check("objektiv: měřítko hloubky bez odlehlých bodů", abs(steady.a - 1.03) < 0.005 && abs(steady.b - 0.05) < 0.02)

// Optika: f/1,4 a 50 mm na 2 m při kinofilmu, poloměr nekonečna 0,4579 mm z políčka 36 mm
let infinity = LensOptics.infinityRadius(focal: 50, aperture: 1.4, distance: 2, format: .fullFrame, width: 3600)
check("optika: rozostření nekonečna", close(infinity, 45.79, 0.02))
var likeLens = LensSettings()
check("optika: rozostření jako 50 mm", close(likeLens.strength(equivalent: 25), 2, 1e-9) && close(likeLens.strength(equivalent: 120), 1, 1e-9))
likeLens.likeFocal = 0
check("optika: rozostření podle záběru", close(likeLens.strength(equivalent: 24), 1, 1e-9))
check("optika: obličej 16 cm na 2 m", close(LensOptics.distance(faceWidth: 0.16 * 24 / 36 / 2, equivalent: 24), 2, 1e-9))
let streakShape = LensFlare.streakProfile(width: 300)
check("anamorfot: pruh světlo nepřidá", close(Double(streakShape[0] + 2 * streakShape.dropFirst().reduce(0, +)), 1, 1e-4)
      && zip(streakShape, streakShape.dropFirst()).allSatisfy { $0 >= $1 })

var pullLens = LensSettings()
pullLens.setFocus(FocusKey(time: 0, x: 0.2))
pullLens.setFocus(FocusKey(time: 3, x: 0.8, pull: 1))
check("přeostření: před, uprostřed, po", pullLens.focus(at: 1).to.x == 0.2 && close(pullLens.focus(at: 3.5).share, 0.5, 1e-9)
      && pullLens.focus(at: 5).share == 1 && pullLens.focus(at: 5).to.x == 0.8)
let lensBack = (try? JSONEncoder().encode(pullLens)).flatMap { try? JSONDecoder().decode(LensSettings.self, from: $0) }
check("objektiv: uložení a načtení", lensBack == pullLens)
check("objektiv: neznámé hodnoty nevadí", (try? JSONDecoder().decode(LensSettings.self, from: Data("{\"depth\":true,\"kind\":\"Budoucí\"}".utf8)))
      .map { $0.depth && $0.kind == .blue && $0.aperture == 1.8 } ?? false)

// Závěrka: dopočítá se jen to, co kamera sama nerozmazala
check("závěrka: krátký čas chybí skoro celý", close(ShutterMath.missing(angle: 180, exposure: 1.0 / 2400, fps: 24), 0.49, 1e-9))
check("závěrka: 1/48 už je 180°", ShutterMath.missing(angle: 180, exposure: 1.0 / 48, fps: 24) < 1e-9
      && ShutterMath.missing(angle: 0, exposure: 0, fps: 24) == 0)
let shiftBy: (Float) -> (x: [Float], y: [Float]) = { ([Float](repeating: $0, count: 64 * 48), [Float](repeating: 0, count: 64 * 48)) }
let fromPast = ShutterMath.field(shiftBy(-0.1), width: 64, height: 48, gap: -1), fromNext = ShutterMath.field(shiftBy(0.2), width: 64, height: 48, gap: 2)
check("závěrka: směr z obou sousedů stejný", close(Double(fromPast.x[9]), 0.1, 1e-6) && close(Double(fromNext.x[9]), 0.1, 1e-6))
var stripes = [UInt8](repeating: 0, count: 64 * 48), movedStripes = stripes
for y in 0..<48 {
    for x in 0..<64 {
        stripes[y * 64 + x] = UInt8((x * 37 + y * 11) % 200)
        movedStripes[y * 64 + x] = UInt8((((x + 4) * 37) + y * 11) % 200)
    }
}
// Bod x leží v druhém obrazu na x − 4.
let fits = ShutterMath.mismatch(stripes, movedStripes, shiftBy(-4.0 / 64), width: 64, height: 48)
let fails = ShutterMath.mismatch(stripes, movedStripes, shiftBy(0), width: 64, height: 48)
check("závěrka: správný posun sedí", fits[24 * 64 + 40] < 1 && fails[24 * 64 + 40] > 10)
let better = ShutterMath.join(MotionField(width: 64, height: 48, x: shiftBy(1).x, y: shiftBy(0).y), fails,
                              MotionField(width: 64, height: 48, x: shiftBy(2).x, y: shiftBy(0).y), fits)
check("závěrka: vybere lepšího souseda", better.x[24 * 64 + 40] == 2)

let weaves = (0..<2000).map { FilmWeave.at(time: Double($0) / 24, fps: 24, amount: SIMD3(1, 1, 1)) }
let spread = (weaves.reduce(0) { $0 + $1.x * $1.x } / 2000).squareRoot(), middle = weaves.reduce(0) { $0 + $1.x } / 2000
check("chvění: velikost a střed", spread > 0.7 && spread < 1.2 && abs(middle) < 0.15 && weaves.allSatisfy { abs($0.x) < 3.6 })
check("chvění: stejný čas dá stejný posun", FilmWeave.at(time: 1.5, fps: 24, amount: SIMD3(1, 1, 1)) == weaves[36])

// Držení telefonu
check("držení: polohy", HoldVote.turns(SIMD3(-1, 0.05, 0.1)) == 0 && HoldVote.turns(SIMD3(0.98, 0, 0.1)) == 2
      && HoldVote.turns(SIMD3(0, -0.95, -0.2)) == 1 && HoldVote.turns(SIMD3(0.1, 0.1, -0.98)) == nil && HoldVote.turns(SIMD3(0.7, 0.7, 0)) == nil)
var hold = HoldVote()
for _ in 0..<3 { hold.add(SIMD3(0, -0.9, -0.3)) }
check("držení: z mála měření se nerozhoduje", hold.winner == nil)
for _ in 0..<12 { hold.add(SIMD3(-1, 0, 0)) }
check("držení: rozhodne většina záběru", hold.winner == 0)
var calm = SettleWatch(), raised = SettleWatch()
check("zámek: ustálený obraz hned", calm.ready(time: 0.01, flat: false, adjusting: false, off: 0.1, moving: false))
check("zámek: ze země počká", !raised.ready(time: 0, flat: true, adjusting: false, off: 0, moving: false)
      && !raised.ready(time: 0.8, flat: false, adjusting: true, off: 1.5, moving: true)
      && !raised.ready(time: 1.2, flat: false, adjusting: false, off: 0.1, moving: false)
      && raised.ready(time: 1.6, flat: false, adjusting: false, off: 0.1, moving: false))
check("zámek: nečeká věčně", { var w = SettleWatch(); return w.ready(time: 4.1, flat: true, adjusting: true, off: 3, moving: true) }())

// Otočení v hotovém souboru: umělá stavba se zvukem před obrazem
func box(_ name: String, _ body: [UInt8]) -> [UInt8] { withUnsafeBytes(of: UInt32(body.count + 8).bigEndian) { Array($0) } + Array(name.utf8) + body }
func track(_ kind: String) -> [UInt8] {
    box("trak", box("tkhd", [UInt8](repeating: 0, count: 84)) + box("mdia", box("hdlr", [UInt8](repeating: 0, count: 8) + Array(kind.utf8) + [0, 0, 0, 0])))
}
let movie = box("ftyp", [1, 2, 3, 4]) + box("mdat", [UInt8](repeating: 9, count: 50)) + box("moov", box("mvhd", [0, 0]) + track("soun") + track("vide"))
let movieFile = FileManager.default.temporaryDirectory.appendingPathComponent("otoceni.mov")
try? Data(movie).write(to: movieFile)
let turnedFile = MovieTurn.set(movieFile, turns: 2, width: 4032, height: 3024)
let afterTurn = (try? Data(contentsOf: movieFile)).map { [UInt8]($0) } ?? []
let differing = zip(movie, afterTurn).enumerated().filter { $0.element.0 != $0.element.1 }.map { $0.offset }
check("otočení: přepíše jen matici obrazu", turnedFile && afterTurn.count == movie.count && (differing.first ?? 0) > movie.count - 80 && !differing.isEmpty)
check("otočení: cizí soubor nechá být", MovieTurn.matrixOffset(size: 20, read: { _, n in [UInt8](repeating: 7, count: n) }) == nil)

// Barva zrna: šedé zrno zůstane šedé v každém gamutu
check("zrno: převod drží neutrální", LogTarget.allCases.allSatisfy { target in
    ColorScience.fromRec709Rows(target).allSatisfy { close(Double($0.x + $0.y + $0.z), 1, 1e-5) }
})

var scopeLens = LensSettings()
check("široký obraz: jen s anamorfotem", scopeLens.wideCrop(width: 4032, height: 3024) == nil)
scopeLens.anamorphic = true
check("široký obraz: 2,39:1 přes celou šířku", scopeLens.wideCrop(width: 4032, height: 3024).map {
    $0.width == 4032 && $0.minX == 0 && close($0.width / $0.height, 2.39, 0.003) && abs($0.midY - 1512) <= 2 && Int($0.minY) % 2 == 0
} ?? false)
check("široký obraz: na výšku se neořezává", scopeLens.wideCrop(width: 3024, height: 4032) == nil)
check("široký obraz: rozostření delšího objektivu", close(scopeLens.strength(equivalent: 26), scopeLens.squeeze, 1e-9))

var puller = FocusPuller()
_ = puller.follow(1, time: 0, sure: false)
for i in 1...12 { _ = puller.follow(3, time: Double(i) / 24, sure: false) }
check("ostřič: kolemjdoucí ho nerozhodí", puller.value == 1)
_ = puller.follow(1.02, time: 0.6, sure: false)
for i in 15...80 { _ = puller.follow(3, time: Double(i) / 24, sure: false) }
check("ostřič: co zůstane, na to přeostří", abs((puller.value ?? 0) - 3) < 0.8)

// Vlastní výpočet pohybu: švih celé kamery a předmět, který jde přes stojící obraz
func texture(_ x: Double, _ y: Double) -> Double {
    128 + 40 * sin(x * 0.21 + 2 * sin(y * 0.047)) + 35 * sin(y * 0.17 + 1.7 * sin(x * 0.061)) + 25 * sin((x + y) * 0.093)
}
func scene(_ width: Int, _ height: Int, _ color: (Int, Int) -> Double) -> [UInt8] {
    (0..<width * height).map { UInt8(min(max(color($0 % width, $0 / width), 0), 255)) }
}
let still = scene(252, 140) { texture(Double($0), Double($1)) }
let panned = scene(252, 140) { texture(Double($0) + 23, Double($1) - 4) }
let panFlow = FlowMath.flow(now: panned, old: still, width: 252, height: 140)
func share(_ flow: FlowMath.Flow?, _ rows: Range<Int>, _ columns: Range<Int>, near goal: (Float, Float)) -> Double {
    guard let flow else { return 0 }
    var good = 0
    for j in rows { for i in columns where hypotf(flow.x[j * 252 + i] * 252 - goal.0, flow.y[j * 252 + i] * 140 - goal.1) < 0.7 { good += 1 } }
    return Double(good) / Double(rows.count * columns.count)
}
check("pohyb: švih kamery", share(panFlow, 15..<125, 30..<220, near: (23, -4)) > 0.95)
func block(_ left: Int) -> [UInt8] {
    scene(252, 140) { x, y in
        x >= left && x < left + 60 && y >= 40 && y < 100 ? texture(Double(x - left) * 1.3 + 300, Double(y) * 1.2 + 90) : texture(Double(x), Double(y))
    }
}
let blockStart = Date()
let blockFlow = FlowMath.flow(now: block(92), old: block(83), width: 252, height: 140)
print("pohyb za \(Int(Date().timeIntervalSince(blockStart) * 1000)) ms")
check("pohyb: předmět se hýbe", share(blockFlow, 48..<92, 102..<142, near: (-9, 0)) > 0.9)
check("pohyb: pozadí stojí", share(blockFlow, 10..<130, 175..<240, near: (0, 0)) > 0.95)

// Korekce klipu
var warmer = ClipGrade()
check("korekce: neutrální nic nemění", (0..<20).allSatisfy {
    let v = Double($0) / 25 + 0.1
    return simd_length(warmer.apply(SIMD3(v, v * 0.9, v * 0.8)) - SIMD3(v, v * 0.9, v * 0.8)) < 1e-6
})
warmer.exposure = 1
let lifted = warmer.apply(SIMD3(repeating: ColorScience.encodeAppleLog(0.18)))
check("korekce: jedna clona zdvojnásobí světlo", close(ColorScience.decodeAppleLog(lifted.x), 0.36, 1e-6))

// Vzhled z obrázků: z barev obarvených známým vzhledem se má vrátit podobný
func fakePictures(_ look: FilmLook) -> [LookMaker.Picture] {
    var seed: UInt64 = 7
    func next() -> Double { // vždycky stejná čísla, aby test nevycházel pokaždé jinak
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 33) / Double(1 << 31)
    }
    return (0..<20).map { _ in
        (0..<900).map { _ in
            let light = 0.18 * exp2(-5.5 + 7.5 * next()), tint = SIMD3(0.6 + 0.8 * next(), 0.8 + 0.4 * next(), 0.6 + 0.8 * next())
            return LookMaker.lab(look.color(tint * light))
        }
    }
}
if let teal = FilmLook.named("Matrix"), let noir = FilmLook.all.first(where: { $0.richness.allSatisfy { $0 == 0 } }) ?? FilmLook.named("Matrix") {
    let copy = LookMaker.make(fakePictures(teal), name: "kopie")
    let grey = LookMaker.lab(copy.color(SIMD3(repeating: 0.12))), real = LookMaker.lab(teal.color(SIMD3(repeating: 0.12)))
    check("vzhled z obrázků: zelený nádech zůstane", grey.y < -1 && real.y < 0)
    check("vzhled z obrázků: hodnoty v mezích", copy.contrast > 0.5 && copy.contrast < 1.05 && copy.color(SIMD3(repeating: 5)).min() > 0.6)
    if noir.richness.allSatisfy({ $0 == 0 }) {
        check("vzhled z obrázků: černobílý zůstane černobílý", LookMaker.recipe(fakePictures(noir)).richness.allSatisfy { $0 == 0 })
    }
}

print(failures == 0 ? "Všechny testy prošly" : "Selhalo testů: \(failures)")
exit(failures == 0 ? 0 : 1)
