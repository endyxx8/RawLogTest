import CoreMedia
import Foundation

struct SimpleError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum FrameSize: String, CaseIterable, Identifiable, Codable {
    case openGate = "Open Gate 4K"
    case uhd = "4K 16:9"
    case openGate2K = "Open Gate 2K"
    case hd = "Full HD"

    var id: String { rawValue }
    /// 2 = ze čtyř bodů senzoru vznikne jeden pixel.
    var scale: Int { self == .hd || self == .openGate2K ? 2 : 1 }
    var isOpenGate: Bool { self == .openGate || self == .openGate2K }

    /// Výsledný rozměr pro daný RAW. Vždy sudý a nikdy větší než senzor.
    func dimensions(rawWidth: Int, rawHeight: Int) -> (width: Int, height: Int) {
        func even(_ v: Int) -> Int { v & ~1 }
        switch self {
        case .openGate: return (even(rawWidth), even(rawHeight))
        case .uhd: return (even(min(3840, rawWidth)), even(min(2160, rawHeight)))
        case .openGate2K: return (even(rawWidth / 2), even(rawHeight / 2))
        case .hd: return (even(min(1920, rawWidth / 2)), even(min(1080, rawHeight / 2)))
        }
    }
}

enum FrameRate: String, CaseIterable, Identifiable, Codable {
    case f23976 = "23.976"
    case f24 = "24"
    case f25 = "25"
    case f2997 = "29.97"
    case f30 = "30"

    var id: String { rawValue }
    /// Přesná délka jednoho snímku.
    var duration: CMTime {
        switch self {
        case .f23976: return CMTime(value: 1001, timescale: 24000)
        case .f24: return CMTime(value: 1000, timescale: 24000)
        case .f25: return CMTime(value: 1000, timescale: 25000)
        case .f2997: return CMTime(value: 1001, timescale: 30000)
        case .f30: return CMTime(value: 1000, timescale: 30000)
        }
    }
    var value: Double { 1 / duration.seconds }
    /// Počet snímků v jedné sekundě časového kódu.
    var base: Int { Int(value.rounded()) }
}

enum MonitorMode: String, CaseIterable, Identifiable, Codable {
    case rec709 = "Rec.709"
    case log = "Log"
    case lut = "LUT"
    case film = "Vzhled"
    case camera = "Kamera"

    var id: String { rawValue }
}

enum GridStyle: String, CaseIterable, Identifiable, Codable {
    case thirds = "Třetiny"
    case golden = "Zlatý řez"
    case quarters = "4 × 4"
    case diagonals = "Úhlopříčky"

    var id: String { rawValue }
}

enum GuideAspect: String, CaseIterable, Identifiable, Codable {
    case scope = "2.39:1"
    case univisium = "2:1"
    case flat = "1.85:1"
    case wide = "16:9"
    case square = "1:1"
    case social = "4:5"
    case vertical = "9:16"

    var id: String { rawValue }
    var ratio: Double {
        switch self {
        case .scope: return 2.39
        case .univisium: return 2
        case .flat: return 1.85
        case .wide: return 16.0 / 9
        case .square: return 1
        case .social: return 4.0 / 5
        case .vertical: return 9.0 / 16
        }
    }

    /// Největší výřez tohoto poměru, který se vejde do obrazu.
    func fit(width: Double, height: Double) -> (width: Double, height: Double) {
        width / height > ratio ? (height * ratio, height) : (width, width / ratio)
    }
}

enum ZebraLevel: String, CaseIterable, Identifiable, Codable {
    case clip = "Přepal"
    case half = "½ EV před"
    case one = "1 EV před"

    var id: String { rawValue }
    var stopsBelowClip: Double {
        switch self {
        case .clip: return 0.07
        case .half: return 0.5
        case .one: return 1
        }
    }
}

enum ClipDestination: String, CaseIterable, Identifiable, Codable {
    case app = "Galerie v aplikaci"
    case photos = "Rovnou do Fotek"

    var id: String { rawValue }
}

/// Textura filmu zapsaná přímo do záznamu. Barvy zůstávají v logu.
/// 8 mm, 16 mm a 35 mm vycházejí z měření skutečných skenů, 70 mm je dopočítaný z velikosti políčka.
enum FilmTexture: String, CaseIterable, Identifiable, Codable {
    case off = "Bez filmu"
    case mm8 = "8mm"
    case mm16 = "16mm"
    case mm35 = "35mm"
    case mm70 = "70mm"

    var id: String { rawValue }

    /// Další profil v řadě, po posledním zase první.
    var next: FilmTexture {
        let all = Self.allCases
        return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]
    }

    /// Vlastnosti filmu odečtené ze skenů a z technických listů. Velikosti jsou v bodech při šířce 4032.
    struct Look {
        /// Síla zrna v logu při střední šedé a její podíl v červené, zelené a modré vrstvě.
        var grain: Float = 0
        var layers = SIMD3<Float>(1, 1, 1)
        /// Jak moc se zrno v barevných vrstvách liší, zvlášť jemné a hrubé. Na skenech je barva proti jasu asi 0,8.
        var apart = SIMD2<Float>(0.32, 0.14)
        /// Chvění obrazu do strany a na výšku v podílu obrazu a kolísání světla, běžná odchylka.
        var weave = SIMD3<Double>(0.0004, 0.0003, 0.002)
        /// Velikost jemného a hrubého zrna, podíl hrubého.
        var fine: Float = 1, coarse: Float = 1, share: Float = 0
        /// O kolik je zrno silnější ve stínech a slabší ve světlech, a odkud kam ve světlech ubývá.
        var shadows: Float = 0, lights: Float = 0
        var fade = SIMD2<Float>(0.5, 0.9)
        /// Kresba od nejjemnějších detailů po hrubé, pro barvy ještě méně (R-G a B-G).
        var detail: [Float] = [1, 1, 1, 1]
        var color = SIMD2<Float>(1, 1)
        /// Jak moc zrno rozrušuje nejjemnější kresbu.
        var breakup: Float = 0
        /// Záře kolem silných světel: síla, dosah a slabé široké rozlití.
        var halation: Float = 0, reach: Float = 1, spill: Float = 0
        /// Zvednutí černé: stálé a podle množství světla v záběru.
        var fog: Float = 0, flare: Float = 0
        /// Vyhlazení při skládání velikostí, aby v měkkém obrazu nebyly vidět čtverečky.
        var blend: Float = 0
    }

    var look: Look {
        switch self {
        case .off: return Look()
        case .mm8:
            return Look(grain: 0.0112, layers: [1.15, 1, 1.05], apart: [0.40, 0.24], weave: [0.0020, 0.0015, 0.010], fine: 2.35, coarse: 7.2, share: 0.44,
                        shadows: 0.10, lights: 0.52, fade: [0.42, 0.78],
                        detail: [0.10, 0.34, 0.78, 1.00], color: [0.80, 0.60], breakup: 0.22,
                        halation: 0.024, reach: 7.0, spill: 0.008, fog: 0.003, flare: 0.010, blend: 0.40)
        case .mm16:
            return Look(grain: 0.0100, layers: [0.92, 1, 1.35], weave: [0.0008, 0.0006, 0.004], fine: 1.85, coarse: 5.2, share: 0.22,
                        shadows: 0.28, lights: 0.28,
                        detail: [0.24, 0.62, 0.95, 1.02], color: [0.85, 0.65], breakup: 0.20,
                        halation: 0.022, reach: 3.2, spill: 0.007, fog: 0.002, flare: 0.008, blend: 0.15)
        case .mm35:
            return Look(grain: 0.0086, layers: [0.90, 1, 1.40], fine: 1.35, coarse: 4.0, share: 0.17,
                        shadows: 0.32, lights: 0.25,
                        detail: [0.56, 0.92, 1.02, 1.03], color: [0.90, 0.75], breakup: 0.15,
                        halation: 0.020, reach: 1.5, spill: 0.006, fog: 0.0015, flare: 0.006)
        case .mm70:
            return Look(grain: 0.0060, layers: [0.90, 1, 1.40], weave: [0.0002, 0.00015, 0.001], fine: 0.85, coarse: 2.6, share: 0.10,
                        shadows: 0.32, lights: 0.25,
                        detail: [0.96, 1.03, 1.03, 1.02], color: [1, 0.90], breakup: 0.10,
                        halation: 0.016, reach: 0.7, spill: 0.004, fog: 0.001, flare: 0.004)
        }
    }
}

struct CameraSettings: Codable, Equatable {
    // Záznam
    var frame = FrameSize.openGate
    var rate = FrameRate.f24
    var codec = ClipCodec.hevc
    var megabits = 200
    var profile = LogTarget.appleLog2
    var recordAudio = true
    var lockExposureOnRecord = true
    var lockWhiteOnRecord = true
    var destination = ClipDestination.app

    // Náhled
    var monitor = MonitorMode.rec709
    var grid = false
    var gridStyle = GridStyle.thirds
    var centerCross = false
    var guide = false
    var guideAspect = GuideAspect.scope
    var guideDim = 0.65
    var guideLine = true
    var level = false
    var zebra = false
    var zebraLevel = ZebraLevel.clip
    var peaking = false
    var falseColor = false
    /// Je vidět graf? Který, to říká `scope`.
    var histogram = true

    // Úpravy obrazu. Nastavení uložené starší verzí je nemá, proto jsou nepovinné.
    private var filmChoice: FilmTexture?
    private var denoiseChoice: Bool?
    private var cornersChoice: Bool?
    private var lookChoice: String?
    private var strengthChoice: Double?
    var film: FilmTexture {
        get { filmChoice ?? .mm35 }
        set { filmChoice = newValue }
    }
    var denoise: Bool {
        get { denoiseChoice ?? true }
        set { denoiseChoice = newValue }
    }
    var fixCorners: Bool {
        get { cornersChoice ?? true }
        set { cornersChoice = newValue }
    }

    /// Napodobený objektiv. Záznam zůstane čistý a ostrý, objektiv a zrno filmu se dopočítají v galerii.
    private var lensChoice: LensSettings?
    var lens: LensSettings {
        get { lensChoice ?? .fresh }
        set { lensChoice = newValue }
    }
    /// Úsporný master: natočí se čistý obraz a zrno dopočítá až galerie. Zrno totiž zabere většinu místa v souboru.
    private var grainLaterChoice: Bool?
    var grainLater: Bool {
        get { grainLaterChoice ?? false }
        set { grainLaterChoice = newValue }
    }
    /// Zrno se nezapisuje do záznamu. S objektivem nikdy, musí přijít až na rozostřený obraz.
    var recordsClean: Bool { lens.isOn || grainLater }
    /// Co se z filmu zapíše rovnou do záznamu.
    var recordedFilm: FilmTexture { recordsClean ? .off : film }

    /// Filmový vzhled náhledu. Do záznamu nejde, ten zůstává v logu.
    var look: String {
        get { lookChoice ?? "Blockbuster" }
        set { lookChoice = newValue }
    }
    var lookStrength: Double {
        get { min(max(strengthChoice ?? 1, 0), 1) }
        set { strengthChoice = newValue }
    }

    /// Soubor .gcsv s pohybem telefonu ke každému klipu, pro stabilizaci v Gyroflow.
    private var gyroChoice: Bool?
    var gyro: Bool {
        get { gyroChoice ?? false }
        set { gyroChoice = newValue }
    }

    /// False color jako EV zóny: barva na každou clonu. Platí jen se zapnutým `falseColor`.
    private var zonesChoice: Bool?
    var zones: Bool {
        get { zonesChoice ?? false }
        set { zonesChoice = newValue }
    }

    /// Skutečný nástavec na objektivu. Mění jen náhled a značku v souboru, ne pixely.
    private var squeezeChoice: AnamorphicSqueeze?
    var squeeze: AnamorphicSqueeze {
        get { squeezeChoice ?? .off }
        set { squeezeChoice = newValue }
    }

    private var slateChoice: Slate?
    var slate: Slate {
        get { slateChoice ?? Slate() }
        set { slateChoice = newValue }
    }

    /// Který graf se ukazuje, nil = žádný. Vypnutím se vybraný druh nezapomene.
    private var scopeChoice: ScopeKind?
    var scope: ScopeKind? {
        get { histogram ? (scopeChoice ?? ScopeKind.histogram) : nil }
        set {
            histogram = newValue != nil
            // Beze změny se nic nezapíše, jinak by předvolba nepoznala, že je právě použitá.
            if let newValue, newValue != (scopeChoice ?? ScopeKind.histogram) { scopeChoice = newValue }
        }
    }

    // Mikrofon. Nil = vstup vybírá iOS.
    var mic: MicChoice?
    private var micBluetoothChoice: Bool?
    private var micGainChoice: [String: Float]?
    var micBluetooth: Bool {
        get { micBluetoothChoice ?? false }
        set { micBluetoothChoice = newValue }
    }
    /// Hlasitost nahrávání podle uid mikrofonu.
    var micGains: [String: Float] {
        get { micGainChoice ?? [:] }
        set { micGainChoice = newValue }
    }

    init() {}

    private static let key = "settings.v1"

    static func load() -> CameraSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(CameraSettings.self, from: data) else {
            return CameraSettings()
        }
        return saved
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

// MARK: Ruční ovládání

enum Shutter: Equatable {
    case auto
    case angle(Double)

    static let angles: [Double] = [45, 90, 144, 172.8, 180, 270, 360]

    func seconds(rate: FrameRate) -> Double? {
        guard case .angle(let degrees) = self else { return nil }
        return degrees / 360 * rate.duration.seconds
    }
}

enum WhiteBalance: Equatable {
    case auto
    case locked
    case manual(kelvin: Double, tint: Double)
}

enum Focus: Equatable {
    case auto
    case locked
    case manual(Float)
}

/// Zachycený RAW snímek bez ohledu na to, odkud přišel.
struct RawFrame {
    let pixels: CVPixelBuffer
    let time: CMTime
    let metadata: [String: Any]
}
