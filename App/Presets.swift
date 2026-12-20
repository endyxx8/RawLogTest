import Combine
import Foundation

/// Uložená sestava kamery. Co v ní chybí (nil), to použití předvolby nechá beze změny.
struct Preset: Identifiable, Equatable {
    enum White: String, Codable {
        case auto, locked, manual
    }

    var id = UUID().uuidString
    var name: String

    // Záznam
    var frame: FrameSize?
    var rate: FrameRate?
    var codec: ClipCodec?
    var megabits: Int?
    var profile: LogTarget?

    // Expozice a bílá
    /// Úhel závěrky ve stupních, 0 = automatická.
    var shutter: Double?
    /// 0 = automatické ISO.
    var iso: Float?
    var white: White?
    var kelvin: Double?
    var tint: Double?

    // Náhled
    var monitor: MonitorMode?
    var look: String?
    var lookStrength: Double?
    var grid: Bool?
    var gridStyle: GridStyle?
    var centerCross: Bool?
    var guide: Bool?
    var guideAspect: GuideAspect?
    var guideDim: Double?
    var guideLine: Bool?
    var level: Bool?
    var zebra: Bool?
    var zebraLevel: ZebraLevel?
    var peaking: Bool?
    var falseColor: Bool?
    var histogram: Bool?
    var scope: ScopeKind?

    init(name: String) { self.name = name }
}

// MARK: Vestavěné

extension Preset {
    static let builtIn: [Preset] = [cinematic, youtube, reels]

    private static var cinematic: Preset {
        var p = Preset(name: "Cinematic 2.39")
        p.id = "builtin.cinematic"
        p.frame = .openGate
        p.rate = .f24
        p.shutter = 180
        p.guide = true
        p.guideAspect = .scope
        p.grid = true
        p.gridStyle = .thirds
        return p
    }

    private static var youtube: Preset {
        var p = Preset(name: "YouTube 16:9")
        p.id = "builtin.youtube"
        p.frame = .uhd
        p.rate = .f25
        p.shutter = 180
        p.guide = false
        p.grid = false
        return p
    }

    private static var reels: Preset {
        var p = Preset(name: "Reels 9:16")
        p.id = "builtin.reels"
        p.frame = .openGate
        p.rate = .f30
        p.shutter = 180
        p.guide = true
        p.guideAspect = .vertical
        p.grid = false
        return p
    }
}

// MARK: Převod z nastavení a zpět

extension Preset {
    /// Cíl ukládání, zvuk a zámky při záznamu sem schválně nepatří: předvolba by je měnila potichu.
    init(name: String, settings s: CameraSettings, shutter: Shutter, iso: Float?, white: WhiteBalance) {
        self.init(name: name)
        frame = s.frame
        rate = s.rate
        codec = s.codec
        megabits = s.megabits
        profile = s.profile
        if case .angle(let degrees) = shutter { self.shutter = degrees } else { self.shutter = 0 }
        self.iso = iso ?? 0
        switch white {
        case .auto: self.white = .auto
        case .locked: self.white = .locked
        case .manual(let kelvin, let tint):
            self.white = .manual
            self.kelvin = kelvin
            self.tint = tint
        }
        monitor = s.monitor
        if s.monitor == .film {
            look = s.look
            lookStrength = s.lookStrength
        }
        grid = s.grid
        gridStyle = s.gridStyle
        centerCross = s.centerCross
        guide = s.guide
        guideAspect = s.guideAspect
        guideDim = s.guideDim
        guideLine = s.guideLine
        level = s.level
        zebra = s.zebra
        zebraLevel = s.zebraLevel
        peaking = s.peaking
        falseColor = s.falseColor
        histogram = s.histogram
        scope = s.scope
    }

    /// Nastavení po použití předvolby. Co telefon neumí, nahradí nejbližší možností.
    func settings(from old: CameraSettings, codecs: [ClipCodec], hasLUT: Bool) -> CameraSettings {
        var s = old
        if let frame { s.frame = frame }
        if let rate { s.rate = rate }
        if let codec {
            if codecs.contains(codec) {
                s.codec = codec
            } else {
                s.codec = codecs.contains(.hevc) ? .hevc : (codecs.first ?? old.codec)
            }
        }
        if let megabits, ClipCodec.hevcRates.contains(megabits) { s.megabits = megabits }
        if let profile { s.profile = profile }
        if let monitor { s.monitor = monitor == .lut && !hasLUT ? .rec709 : monitor }
        if let look, FilmLook.named(look) != nil { s.look = look }
        if let lookStrength { s.lookStrength = lookStrength }
        applyAids(to: &s)
        return s
    }

    private func applyAids(to s: inout CameraSettings) {
        if let grid { s.grid = grid }
        if let gridStyle { s.gridStyle = gridStyle }
        if let centerCross { s.centerCross = centerCross }
        if let guide { s.guide = guide }
        if let guideAspect { s.guideAspect = guideAspect }
        if let guideDim { s.guideDim = min(max(guideDim, 0), 1) }
        if let guideLine { s.guideLine = guideLine }
        if let level { s.level = level }
        if let zebra { s.zebra = zebra }
        if let zebraLevel { s.zebraLevel = zebraLevel }
        if let peaking { s.peaking = peaking }
        if let falseColor { s.falseColor = falseColor }
        // Starší předvolby znají jen histogram.
        if let histogram { s.scope = histogram ? (scope ?? ScopeKind.histogram) : nil }
    }

    var shutterValue: Shutter? {
        guard let shutter else { return nil }
        return shutter > 0 ? Shutter.angle(min(shutter, 360)) : Shutter.auto
    }

    var whiteValue: WhiteBalance? {
        guard let white else { return nil }
        switch white {
        case .auto: return .auto
        case .locked: return .locked
        case .manual: return .manual(kelvin: kelvin ?? 5600, tint: tint ?? 0)
        }
    }

    /// Krátký popis na kartičku.
    var summary: String {
        var parts: [String] = []
        if let rate { parts.append("\(rate.rawValue) fps") }
        if let frame { parts.append(frame.rawValue) }
        if let shutter {
            if shutter == 0 {
                parts.append("Auto")
            } else {
                parts.append(String(format: shutter == shutter.rounded() ? "%.0f°" : "%.1f°", shutter))
            }
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: Ukládání

extension Preset: Codable {
    enum CodingKeys: String, CodingKey {
        case id, name, frame, rate, codec, megabits, profile
        case shutter, iso, white, kelvin, tint
        case monitor, look, lookStrength, grid, gridStyle, centerCross, guide, guideAspect, guideDim, guideLine
        case level, zebra, zebraLevel, peaking, falseColor, histogram, scope
    }

    /// Chybějící nebo neznámý údaj předvolbu nezahodí, jen se při použití přeskočí.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            try? values.decode(type, forKey: key)
        }
        self.init(name: read(String.self, .name) ?? "Předvolba")
        if let saved = read(String.self, .id) { id = saved }
        frame = read(FrameSize.self, .frame)
        rate = read(FrameRate.self, .rate)
        codec = read(ClipCodec.self, .codec)
        megabits = read(Int.self, .megabits)
        profile = read(LogTarget.self, .profile)
        shutter = read(Double.self, .shutter)
        iso = read(Float.self, .iso)
        white = read(White.self, .white)
        kelvin = read(Double.self, .kelvin)
        tint = read(Double.self, .tint)
        monitor = read(MonitorMode.self, .monitor)
        look = read(String.self, .look)
        lookStrength = read(Double.self, .lookStrength)
        grid = read(Bool.self, .grid)
        gridStyle = read(GridStyle.self, .gridStyle)
        centerCross = read(Bool.self, .centerCross)
        guide = read(Bool.self, .guide)
        guideAspect = read(GuideAspect.self, .guideAspect)
        guideDim = read(Double.self, .guideDim)
        guideLine = read(Bool.self, .guideLine)
        level = read(Bool.self, .level)
        zebra = read(Bool.self, .zebra)
        zebraLevel = read(ZebraLevel.self, .zebraLevel)
        peaking = read(Bool.self, .peaking)
        falseColor = read(Bool.self, .falseColor)
        histogram = read(Bool.self, .histogram)
        scope = read(ScopeKind.self, .scope)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encodeIfPresent(frame, forKey: .frame)
        try values.encodeIfPresent(rate, forKey: .rate)
        try values.encodeIfPresent(codec, forKey: .codec)
        try values.encodeIfPresent(megabits, forKey: .megabits)
        try values.encodeIfPresent(profile, forKey: .profile)
        try values.encodeIfPresent(shutter, forKey: .shutter)
        try values.encodeIfPresent(iso, forKey: .iso)
        try values.encodeIfPresent(white, forKey: .white)
        try values.encodeIfPresent(kelvin, forKey: .kelvin)
        try values.encodeIfPresent(tint, forKey: .tint)
        try values.encodeIfPresent(monitor, forKey: .monitor)
        try values.encodeIfPresent(look, forKey: .look)
        try values.encodeIfPresent(lookStrength, forKey: .lookStrength)
        try values.encodeIfPresent(grid, forKey: .grid)
        try values.encodeIfPresent(gridStyle, forKey: .gridStyle)
        try values.encodeIfPresent(centerCross, forKey: .centerCross)
        try values.encodeIfPresent(guide, forKey: .guide)
        try values.encodeIfPresent(guideAspect, forKey: .guideAspect)
        try values.encodeIfPresent(guideDim, forKey: .guideDim)
        try values.encodeIfPresent(guideLine, forKey: .guideLine)
        try values.encodeIfPresent(level, forKey: .level)
        try values.encodeIfPresent(zebra, forKey: .zebra)
        try values.encodeIfPresent(zebraLevel, forKey: .zebraLevel)
        try values.encodeIfPresent(peaking, forKey: .peaking)
        try values.encodeIfPresent(falseColor, forKey: .falseColor)
        try values.encodeIfPresent(histogram, forKey: .histogram)
        try values.encodeIfPresent(scope, forKey: .scope)
    }
}

/// Vlastní předvolby. Leží mimo CameraSettings, aby jejich změna neohrozila uložené nastavení.
final class PresetStore: ObservableObject {
    @Published private(set) var presets: [Preset] = []

    private static let key = "presets.v1"

    init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let saved = try? JSONDecoder().decode([Preset].self, from: data) else { return }
        presets = saved
    }

    func add(_ preset: Preset) {
        var added = preset
        added.name = freeName(preset.name, except: nil)
        presets.append(added)
        save()
    }

    func rename(_ preset: Preset, to name: String) {
        guard let i = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        presets[i].name = freeName(name, except: preset.id)
        save()
    }

    func delete(_ preset: Preset) {
        presets.removeAll { $0.id == preset.id }
        save()
    }

    /// Dvě předvolby stejného jména by od sebe nešly poznat.
    private func freeName(_ wanted: String, except id: String?) -> String {
        let trimmed = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Předvolba" : String(trimmed.prefix(30))
        let taken = Set((Preset.builtIn + presets).filter { $0.id != id }.map { $0.name })
        var name = base
        var number = 2
        while taken.contains(name) {
            name = "\(base) \(number)"
            number += 1
        }
        return name
    }

    private func save() {
        if let data = try? JSONEncoder().encode(presets) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
