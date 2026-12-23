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

print(failures == 0 ? "Všechny testy prošly" : "Selhalo testů: \(failures)")
exit(failures == 0 ? 0 : 1)
