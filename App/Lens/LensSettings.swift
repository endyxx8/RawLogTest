import Foundation

/// Kam se smí rozostřovat.
enum BlurSide: String, Codable, CaseIterable, Identifiable {
    case both = "Všude"
    case back = "Pozadí"
    case front = "Popředí"

    var id: String { rawValue }
}

/// Jak velké políčko napodobený objektiv kreslí. Větší políčko chce pro stejný záběr delší ohnisko, a to víc rozostřuje.
enum LensFormat: String, Codable, CaseIterable, Identifiable {
    case super35 = "Super 35"
    case fullFrame = "Full frame"
    case large = "65 mm"

    var id: String { rawValue }
    /// Šířka políčka v milimetrech.
    var width: Double {
        switch self {
        case .super35: return 24.9
        case .fullFrame: return 36
        case .large: return 54.1
        }
    }
}

/// Co se od určitého času ostří. Místo je ve vzpřímeném obrazu 0–1.
struct FocusKey: Codable, Equatable, Hashable, Identifiable {
    var time = 0.0
    var x = 0.5
    var y = 0.5
    /// Ostří na obličej nejblíž tomuhle místu, i když se pohne.
    var face = true
    /// Jak dlouho trvá přeostření z předchozího místa.
    var pull = 0.8

    var id: Double { time }
}

/// Charakter anamorfotu.
enum AnamorphicKind: String, Codable, CaseIterable, Identifiable {
    case clean = "Čistý"
    case blue = "Modrý"
    case vintage = "Vintage"

    var id: String { rawValue }

    var hint: String {
        switch self {
        case .clean: return "Moderní objektiv: oválný bokeh, odlesky jen u nejsilnějších světel."
        case .blue: return "Klasika sci-fi filmů: dlouhé modré pruhy přes celý obraz."
        case .vintage: return "Staré sklo: teplé pruhy, měkké rohy, víc závoje a odlesků."
        }
    }

    /// Barva pruhu v lineárním světle. Modrá vychází z odrazivosti antireflexní vrstvy naladěné na 600 nm.
    var streak: SIMD3<Float> {
        switch self {
        case .clean: return SIMD3(0.55, 0.70, 1.00)
        case .blue: return SIMD3(0.18, 0.40, 1.00)
        case .vintage: return SIMD3(1.00, 0.55, 0.20)
        }
    }

    /// Síla: pruh, odlesky, závoj, prohnutí, měkkost rohů, ztmavení rohů.
    var levels: (streak: Double, ghosts: Double, veil: Double, bend: Double, soft: Double, dark: Double) {
        switch self {
        case .clean: return (0.35, 0.25, 0.004, 0.010, 0.15, 0.15)
        case .blue: return (1.00, 0.70, 0.008, 0.022, 0.40, 0.30)
        case .vintage: return (0.75, 1.00, 0.016, 0.035, 0.90, 0.50)
        }
    }
}

/// Celé nastavení objektivu u klipu. Všechno je dopočítané až po natáčení, takže jde kdykoli změnit.
struct LensSettings: Equatable, Hashable {
    static let stops = [1.2, 1.4, 1.8, 2.0, 2.8, 4.0, 5.6, 8.0]

    var depth = false
    var aperture = 1.8
    var format = LensFormat.fullFrame
    var side = BlurSide.both
    static let lenses = [0.0, 35, 50, 85, 135]
    /// Rozostření jako od delšího objektivu v mm při stejně velké osobě v záběru, 0 = podle ohniska, kterým se točilo.
    /// Telefon točí na široko, a tam ani velká kamera moc nerozmaže.
    var likeFocal = 50.0
    /// Kolikrát víc než skutečná optika, 1 = přesně podle fyziky.
    var boost = 1.0
    /// Vzdálenost ostré roviny v metrech, nil = odhad podle velikosti obličeje.
    var distance: Double?
    var keys = [FocusKey()]
    /// Počet lamel clony, 0 = dokonale kulatá.
    var blades = 9
    /// Jak moc tubus na krajích ořezává kotoučky.
    var catEye = 0.35
    /// Okraj kotoučku: záporný měkký, kladný s obroučkou.
    var ring = 0.0
    /// Zelený a fialový lem za a před rovinou ostrosti.
    var fringe = 0.3
    /// Záběr se při přeostření nepatrně přiblíží jako u skutečného skla.
    var breathing = true

    var anamorphic = false
    var kind = AnamorphicKind.blue
    /// Kolikrát objektiv stlačuje šířku, podle toho je bokeh oválný.
    var squeeze = 2.0
    var streak = 1.0
    var ghosts = 1.0
    var veil = 1.0
    var bend = 1.0

    /// Široký obraz 2,39:1. Anamorfot vidí do šířky jako kratší objektiv, ale rozostřuje jako ten dlouhý.
    var wide = true

    static let angles = [0.0, 90, 180, 270]
    /// Úhel závěrky, do kterého se dopočítá neostrost pohybem, 0 = nechat tak, jak ji zachytil telefon.
    var shutter = 0.0
    /// Jemné chvění obrazu a dýchání jasu jako ve filmové kameře. Bez filmu nedělá nic.
    var weave = false

    static let off = LensSettings()
    /// S čím se začíná natáčet: pohyb jako z filmové kamery.
    static let fresh: LensSettings = {
        var lens = LensSettings()
        lens.shutter = 180
        lens.weave = true
        return lens
    }()

    /// Napodobuje se jiné sklo, záznam proto musí zůstat čistý.
    var isOn: Bool { depth || anamorphic }
    var isWide: Bool { anamorphic && wide }

    /// Co z obrazu zbyde v širokém formátu, nil = celý. Záběr na výšku se neořezává.
    func wideCrop(width: Int, height: Int) -> CGRect? {
        guard isWide, width > height else { return nil }
        let tall = Int((Double(width) / 2.39 / 2).rounded()) * 2
        guard tall < height else { return nil }
        return CGRect(x: 0, y: (height - tall) / 4 * 2, width: width, height: tall)
    }

    /// Galerie má na obrazu co počítat.
    var isNeeded: Bool { isOn || shutter > 0 }

    /// Kolikrát se zvětší rozostření proti ohnisku záběru. Osoba je pro delší objektiv dál přesně tolikrát, kolikrát
    /// je delší, takže rozostření dálky roste s ohniskem přímo.
    func strength(equivalent: Double) -> Double {
        // Anamorfot 2× se stejným úhlem do šířky má dvojnásobné ohnisko, o tolik víc proto rozostří.
        boost * max(likeFocal / max(equivalent, 1), isWide ? squeeze : 1, 1)
    }

    /// Klíče seřazené podle času, vždycky aspoň jeden.
    var focus: [FocusKey] { keys.isEmpty ? [FocusKey()] : keys.sorted { $0.time < $1.time } }

    /// Přidá ostření v daném čase, blízký klíč nahradí.
    mutating func setFocus(_ key: FocusKey) {
        var all = keys.filter { abs($0.time - key.time) > 0.15 }
        all.append(key)
        // Dokud je klíč jediný, platí od začátku klipu.
        if all.count == 1 { all[0].time = 0 }
        keys = all.sorted { $0.time < $1.time }
    }

    /// Který klíč platí, který byl před ním, a jak daleko je přeostření (0–1).
    func focus(at time: Double) -> (from: FocusKey, to: FocusKey, share: Double) {
        let all = focus
        let i = all.lastIndex { $0.time <= time } ?? 0
        guard i > 0 else { return (all[i], all[i], 1) }
        let t = min(max((time - all[i].time) / max(all[i].pull, 0.04), 0), 1)
        // Rozjezd i dojezd plynulý, jak když ostřič otáčí kroužkem.
        return (all[i - 1], all[i], t * t * t * (t * (t * 6 - 15) + 10))
    }
}

extension LensSettings: Codable {
    private enum Key: String, CodingKey {
        case depth, aperture, format, side, likeFocal, boost, distance, keys, blades, catEye, ring, fringe, breathing
        case anamorphic, kind, squeeze, streak, ghosts, veil, bend, shutter, weave, wide
    }

    /// Chybějící nebo neznámé hodnoty nahradí výchozí, aby šel přečíst i zápis jiné verze.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        func read<T: Decodable>(_ key: Key, _ fallback: T) -> T { (try? box.decode(T.self, forKey: key)) ?? fallback }
        let base = LensSettings()
        depth = read(.depth, base.depth)
        aperture = read(.aperture, base.aperture)
        format = read(.format, base.format)
        side = read(.side, base.side)
        likeFocal = read(.likeFocal, base.likeFocal)
        boost = read(.boost, base.boost)
        distance = try? box.decode(Double.self, forKey: .distance)
        keys = read(.keys, base.keys)
        blades = read(.blades, base.blades)
        catEye = read(.catEye, base.catEye)
        ring = read(.ring, base.ring)
        fringe = read(.fringe, base.fringe)
        breathing = read(.breathing, base.breathing)
        anamorphic = read(.anamorphic, base.anamorphic)
        kind = read(.kind, base.kind)
        squeeze = read(.squeeze, base.squeeze)
        streak = read(.streak, base.streak)
        ghosts = read(.ghosts, base.ghosts)
        veil = read(.veil, base.veil)
        bend = read(.bend, base.bend)
        shutter = read(.shutter, base.shutter)
        weave = read(.weave, base.weave)
        wide = read(.wide, base.wide)
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        try box.encode(depth, forKey: .depth)
        try box.encode(aperture, forKey: .aperture)
        try box.encode(format, forKey: .format)
        try box.encode(side, forKey: .side)
        try box.encode(likeFocal, forKey: .likeFocal)
        try box.encode(boost, forKey: .boost)
        try box.encodeIfPresent(distance, forKey: .distance)
        try box.encode(keys, forKey: .keys)
        try box.encode(blades, forKey: .blades)
        try box.encode(catEye, forKey: .catEye)
        try box.encode(ring, forKey: .ring)
        try box.encode(fringe, forKey: .fringe)
        try box.encode(breathing, forKey: .breathing)
        try box.encode(anamorphic, forKey: .anamorphic)
        try box.encode(kind, forKey: .kind)
        try box.encode(squeeze, forKey: .squeeze)
        try box.encode(streak, forKey: .streak)
        try box.encode(ghosts, forKey: .ghosts)
        try box.encode(veil, forKey: .veil)
        try box.encode(bend, forKey: .bend)
        try box.encode(shutter, forKey: .shutter)
        try box.encode(weave, forKey: .weave)
        try box.encode(wide, forKey: .wide)
    }
}

/// Fyzika tenké čočky.
enum LensOptics {
    /// Ohnisko napodobeného objektivu v milimetrech. `equivalent` je ohnisko přepočtené na kinofilm.
    static func focal(equivalent: Double, format: LensFormat) -> Double { equivalent * format.width / 36 }

    /// Poloměr rozostření nekonečna v pixelech obrazu širokého `width`.
    /// Bod ve vzdálenosti z má poloměr K · (1 − zf/z), za rovinou kladný, před ní záporný.
    static func infinityRadius(focal: Double, aperture: Double, distance: Double, format: LensFormat, width: Double) -> Double {
        let zf = max(distance * 1000, focal * 4)
        return 0.5 * width / format.width * focal * focal / (aperture * (zf - focal))
    }

    /// O kolik se obraz při ostření zblízka zvětší proti ostření na nekonečno.
    static func breathing(focal: Double, distance: Double) -> Double {
        let zf = max(distance * 1000, focal * 4)
        return zf / (zf - focal)
    }

    /// Vzdálenost obličeje podle jeho šířky v obrazu. Rámeček z Vision je široký asi 16 cm.
    static func distance(faceWidth: Double, equivalent: Double) -> Double {
        guard faceWidth > 0.005 else { return 2 }
        return min(max(0.16 * equivalent / 36 / faceWidth, 0.25), 30)
    }
}

/// Kde leží ostrá rovina a jak rychle od ní rozostření roste. Blízkost ze sítě je jen poměrná, metry se musejí odhadnout.
struct FocusScale: Equatable {
    /// Blízkost ostré roviny proti nekonečnu krát tohle číslo dá metry: vzdálenost = scale / blízkost.
    var scale: Double
    /// Rozdíl blízkosti, na který se vztahuje jednotka rozostření.
    var span: Double

    /// Bez obličeje i bez ruční vzdálenosti: nejbližší věci v záběru bývají zhruba na metr daleko.
    static let nearestMetres = 1.2

    static func usual(near: Double, far: Double) -> Double { max(near - far, 1e-3) * nearestMetres }

    /// Při ostření do dálky by se jednotka podle nekonečna blížila nule a rozmazalo by se všechno. Bere se proto i popředí.
    static func span(focus: Double, near: Double, far: Double) -> Double {
        max(focus - far, (near - focus) / 3, 0.02 * (near - far), 1e-3)
    }

    /// Vzdálenost, pro kterou má nekonečno právě jednotkové rozostření.
    var unitDistance: Double { scale / span }
}

/// Ostřič u kamery. Sleduje plynule a nepřeskočí na každého, kdo projde před tím, na co se ostří.
struct FocusPuller {
    /// Jak dlouho vydrží, než uvěří, že se má ostřit jinam.
    static let patience = 0.8
    private(set) var value: Float?
    private var doubt: Double?

    /// `sure` = ostří se na obličej, který je opravdu vidět, tam není co ověřovat.
    mutating func follow(_ wanted: Float, time: Double, sure: Bool) -> Float {
        guard let now = value else {
            value = wanted
            return wanted
        }
        var speed: Float = 0.2
        if abs(wanted - now) > 0.25 * max(wanted, 0.1) {
            let since = doubt ?? time
            doubt = since
            speed = sure ? 0.35 : time - since < Self.patience ? 0 : 0.15
        } else {
            doubt = nil
        }
        let next = now + (wanted - now) * speed
        value = next
        return next
    }

    /// Přeostření podle klíčů jede přesně, bez čekání.
    mutating func set(_ exact: Float) {
        value = exact
        doubt = nil
    }
}

/// Odlesky anamorfotu. Hodnoty vyšly z maticového výpočtu objektivu s válcovým nástavcem 2×: světlo odražené mezi
/// dvěma válcovými plochami zůstane svisle ostré a vodorovně se rozleje do pruhu.
enum LensFlare {
    struct Ghost {
        /// Kde odlesk leží: násobek polohy světla od středu obrazu.
        let place: SIMD2<Float>
        /// Poloviční velikost, podíl šířky obrazu.
        let size: SIMD2<Float>
        let color: SIMD3<Float>
        let power: Float
    }

    static let ghosts: [Ghost] = [
        Ghost(place: SIMD2(-1.07, -1.07), size: SIMD2(0.022, 0.044), color: SIMD3(0.32, 0.45, 1), power: 1.0),
        Ghost(place: SIMD2(-1.02, -0.68), size: SIMD2(0.006, 0.080), color: SIMD3(0.20, 0.55, 1), power: 0.8),
        Ghost(place: SIMD2(0.51, 0.22), size: SIMD2(0.008, 0.107), color: SIMD3(0.40, 0.30, 1), power: 0.6),
        Ghost(place: SIMD2(-0.55, 0.48), size: SIMD2(0.010, 0.120), color: SIMD3(0.25, 0.40, 1), power: 0.4),
        Ghost(place: SIMD2(-0.35, -0.10), size: SIMD2(0.035, 0.052), color: SIMD3(0.30, 0.80, 0.9), power: 0.7),
        Ghost(place: SIMD2(-1.38, -1.38), size: SIMD2(0.054, 0.106), color: SIMD3(0.45, 0.30, 1), power: 1.2),
        Ghost(place: SIMD2(-0.22, -0.65), size: SIMD2(0.038, 0.078), color: SIMD3(1.00, 0.55, 0.3), power: 0.5),
        Ghost(place: SIMD2(0.58, 0.21), size: SIMD2(0.070, 0.097), color: SIMD3(0.55, 0.40, 1), power: 0.9),
    ]

    /// Průběh pruhu od středu k okraji pro obraz široký `width` bodů. Součet přes celou šířku je 1.
    static func streakProfile(width: Int) -> [Float] {
        var profile = [Double](repeating: 0, count: width)
        for i in 0..<width {
            // Změřeno na záběrech objektivů I-Vision 2× a DZO Arcana 1,5×: krátké silné jádro, dlouhá část skoro
            // stálého jasu s jasným koncem a slabý zbytek, který je vidět jen u slunce.
            let x = Double(i) / Double(width), core = x / 0.08, long = x / 0.3
            profile[i] = 0.58 * max(1 - core * core, 0).squareRoot() + pow(max(1 - long * long, 0), 0.8) + 0.05 * exp(-x / 0.5)
        }
        let sum = profile[0] + 2 * profile.dropFirst().reduce(0, +)
        return profile.map { Float($0 / sum) }
    }
}
