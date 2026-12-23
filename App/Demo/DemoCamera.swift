#if targetEnvironment(simulator)
import AVFoundation
import UIKit
import simd

/// Simulátor nemá kameru. Tahle náhražka posílá uměle spočítaný RAW snímek,
/// aby šel vyzkoušet celý řetězec od RAW po uložený soubor.
final class DemoCamera {
    /// Známá scéna: barvy zadané v lineárním Apple Gamut, aby šel výsledek zkontrolovat.
    static let patches: [SIMD3<Double>] = [
        SIMD3(0.18, 0.18, 0.18), SIMD3(0.90, 0.90, 0.90), SIMD3(0.02, 0.02, 0.02),
        SIMD3(0.40, 0.12, 0.08), SIMD3(0.10, 0.30, 0.12), SIMD3(0.08, 0.12, 0.35),
        SIMD3(0.45, 0.28, 0.20), SIMD3(0.50, 0.42, 0.08),
    ]
    static let colorMatrix: [Double] = [0.95, -0.35, -0.08, -0.45, 1.35, 0.12, -0.08, 0.22, 0.55]
    static let baselineExposure = 1.0
    static let saturation = 0.86
    static let noise = SIMD2<Double>(0.0006, 0.000002)
    /// Uprostřed leží šedá karta v teplejším světle. Po změření má být neutrální.
    private static let greyCard = DemoScript.name?.hasSuffix("greycard") ?? false
    /// Bílá zeď pro kalibraci objektivu. Rohy tmavnou mimo střed a každá barva jinak, ať je co měřit.
    private static let wall = DemoScript.name?.hasSuffix("calibration") ?? false
    static let wallFalloff = LensFalloff(red: SIMD3(4.3, -3.5, 1.35), green: LensFalloff.curve,
                                         blue: SIMD3(3.4, -2.8, 1.05), center: SIMD2(0.03, -0.02))

    var duration = 1.0 / 24
    private let queue = DispatchQueue(label: "demo.camera")
    private var buffer: CVPixelBuffer?
    private var metadata: [String: Any] = [:]
    private var onFrame: ((RawFrame) -> Void)?

    func start(_ onFrame: @escaping (RawFrame) -> Void) {
        queue.async {
            self.onFrame = onFrame
            self.makeScene()
            self.next(at: .now())
        }
    }

    private func next(at deadline: DispatchTime) {
        queue.asyncAfter(deadline: deadline) {
            if let buffer = self.buffer {
                self.onFrame?(RawFrame(pixels: buffer, time: CMClockGetTime(CMClockGetHostTimeClock()),
                                       metadata: self.metadata))
            }
            self.next(at: max(deadline + self.duration, .now()))
        }
    }

    private func makeScene() {
        let width = 4032, height = 3024
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_14Bayer_RGGB, attributes as CFDictionary, &created)
        guard let pixels = created else { return }

        let n = Self.colorMatrix
        let camera = simd_double3x3(rows: [SIMD3(n[0], n[1], n[2]), SIMD3(n[3], n[4], n[5]), SIMD3(n[6], n[7], n[8])])
        let white = camera * ColorScience.xyToXYZ(ColorScience.d65)
        let neutral = white / white.y
        // Scéna -> XYZ -> kamera, ve stejném měřítku, jaké aplikace při vyvolání odstraní.
        let toCamera = simd_double3x3(diagonal: 1 / SIMD3(repeating: white.y)) * camera
            * ColorScience.rgbToXYZ(.appleLog2)
        let gain = exp2(-Self.baselineExposure)

        // Normální rozložení, v obrazu se z něj vybírá podle polohy.
        let random = (0..<65536).map { _ -> Double in
            (-2 * log(Double.random(in: 1e-9..<1))).squareRoot() * cos(2 * .pi * Double.random(in: 0..<1))
        }
        let corner = RawProcessor.cornerCurve

        CVPixelBufferLockBaseAddress(pixels, [])
        let base = CVPixelBufferGetBaseAddress(pixels)!
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        DispatchQueue.concurrentPerform(iterations: height) { y in
            let line = (base + y * rowBytes).assumingMemoryBound(to: UInt16.self)
            for x in 0..<width {
                let value = toCamera * Self.scene(Double(x) / Double(width), Double(y) / Double(height)) * gain
                let channel = (x & 1 == 0 && y & 1 == 0) ? 0 : (x & 1 == 1 && y & 1 == 1) ? 2 : 1
                let dx = (Double(x) + 0.5 - 2016) / 2520, dy = (Double(y) + 0.5 - 1512) / 2520
                let r2 = dx * dx + dy * dy
                var dark = exp2(-r2 * (corner.x + r2 * (corner.y + r2 * corner.z)))
                if Self.wall {
                    let ox = dx - Self.wallFalloff.center.x, oy = dy - Self.wallFalloff.center.y
                    dark = exp2(-Self.wallFalloff.ev(r2: ox * ox + oy * oy)[channel])
                }
                let clean = max(value[channel] * dark, 0)
                let place = (y &* 40503 &+ x &* 30011 &+ (x &* y) % 8191) & 65535
                let sigma = (Self.noise.x * clean + Self.noise.y).squareRoot()
                let noisy = min(clean + random[place] * sigma, Self.saturation)
                line[x] = UInt16(min(max(noisy * 14335 + 2048, 0), 16383).rounded())
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        buffer = pixels
        metadata = ["{TIFF}": ["Make": "Apple", "Model": "iPhone Simulator"],
                    "{Exif}": ["LensModel": "Simulator 6.86mm f/1.78", "FocalLenIn35mmFilm": 24],
                    "{DNG}": [
            "BlackLevel": [2048, 2048, 2048, 2048], "WhiteLevel": 16383,
            "AsShotNeutral": [neutral.x, neutral.y, neutral.z],
            "ColorMatrix1": n, "ColorMatrix2": n,
            "CalibrationIlluminant1": 17, "CalibrationIlluminant2": 21,
            "BaselineExposure": Self.baselineExposure,
        ] as [String: Any]]
    }

    /// Nahoře obloha s přepáleným sluncem, uprostřed vzorník, dole stupnice šedé.
    private static func scene(_ u: Double, _ v: Double) -> SIMD3<Double> {
        // Zeď osvětlená trochu víc zleva, ten přechod má kalibrace poznat a zahodit.
        if wall { return SIMD3(repeating: 0.30 * exp2(0.2 * (0.5 - u))) }
        if greyCard, abs(u - 0.5) < 0.15, abs(v - 0.5) < 0.15 { return SIMD3(0.21, 0.18, 0.13) }
        if v > 0.42 && v < 0.62 && u > 0.1 && u < 0.9 {
            let position = (u - 0.1) / 0.8 * Double(patches.count)
            let inside = position - position.rounded(.down)
            return inside > 0.06 && inside < 0.94 ? patches[Int(position)] : SIMD3(repeating: 0.05)
        }
        if v > 0.75 {
            let stop = (u * 11).rounded(.down) - 7 // od -7 do +3 EV okolo střední šedé
            return SIMD3(repeating: 0.18 * exp2(stop))
        }
        let dx: Double = (u - 0.72) * 4 / 3, dy: Double = v - 0.18
        let sun: Double = exp(-(dx * dx + dy * dy) / 0.004)
        let high = SIMD3<Double>(0.18, 0.30, 0.55) * (1.1 - v)
        let sky = high + SIMD3<Double>(0.35, 0.22, 0.12) * v
        let hill = 0.36 + 0.05 * sin(u * 9) + 0.02 * sin(u * 31)
        let texture: Double = 1 + 0.5 * sin(u * 400) * sin(v * 300)
        let ground = SIMD3<Double>(0.06, 0.09, 0.04) * texture
        return v > hill ? ground : sky + SIMD3(repeating: 6 * sun)
    }
}

/// Podle argumentu -demo připraví aplikaci na snímek obrazovky.
enum DemoScript {
    static var name: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-demo"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    static func run(_ engine: CameraEngine) {
        guard let name else { return }
        // Ukázky počítají s vestavěnými rohy. Kalibrace z umělé zdi by jim jinak zůstala.
        engine.resetLensFalloff()
        var s = CameraSettings()
        s.destination = .app
        s.grid = true
        s.guide = true
        s.film = .off // barvy se porovnávají se známou scénou
        switch name {
        case "record-film", "film", "film8":
            s.film = name == "film8" ? .mm8 : .mm35
            s.guide = false
            s.grid = false
        case "tools":
            s.falseColor = true
            s.level = true
            s.guide = false
        case "log":
            s.monitor = .log
            s.zebra = true
            s.guideAspect = .wide
            s.guideDim = 1
        case let look where look.hasSuffix("look"):
            s.monitor = .film
            s.look = look.hasPrefix("portrait") ? "Kmotr" : "Matrix"
            s.guide = false
        case "uhd":
            s.frame = .uhd
            s.peaking = true
            s.grid = false
        case "landscape-waveform", "portrait-waveform":
            s.scope = .waveform
            s.guide = false
        case "landscape-parade":
            s.scope = .parade
            s.guide = false
        case "landscape-vectorscope":
            s.scope = .vectorscope
            s.guide = false
        case "landscape-greycard":
            s.guide = false
            s.grid = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { engine.useGreyCard() }
        case "record-appleLog":
            s.profile = .appleLog
            s.frame = .uhd
        case "landscape-anamorphic", "portrait-anamorphic", "record-anamorphic":
            // Náhled se roztáhne, klip zůstane stažený a dostane poměr pixelu.
            s.squeeze = name.hasPrefix("portrait") ? .x155 : .x200
            s.gyro = name.hasPrefix("record")
        case "landscape-zones", "portrait-zones":
            s.falseColor = true
            s.zones = true
            s.guide = false
        case "landscape-calibration", "portrait-calibration":
            s.guide = false
            s.grid = false
            s.fixCorners = false // zeď je vidět i s tmavými rohy, kalibrace je pak zapne
        case "crash":
            s.gyro = true // data gyroskopu musí pád přežít s klipem
        default: break
        }
        DemoLens.prepare(name, &s)
        engine.settings = s
        DemoShots.prepare(name, engine: engine)
        let landscape = !name.contains("portrait")
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscapeRight : .portrait))
        }
        if name.hasPrefix("record") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { engine.startRecording() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) { engine.stopRecording() }
        }
        if name == "crash" { // natvrdo, bez možnosti cokoli uklidit
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { engine.startRecording() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) { kill(getpid(), SIGKILL) }
        }
        if name == "objektiv" { Task.detached { await DemoLens.run() } }
        if name == "export" { Task.detached { await exportSamples() } }
    }

    /// Vyexportuje natočené klipy všemi způsoby, aby šly barvy a ořez porovnat se známou scénou.
    private static func exportSamples() async {
        let files = FileManager.default
        let documents = files.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("export")
        try? files.removeItem(at: folder)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let clips = ((try? files.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "mov" }
            .sorted { ClipName.sortKey($0.lastPathComponent) < ClipName.sortKey($1.lastPathComponent) }

        var jobs: [(String, Int, ExportOptions)] = []
        jobs.append(("full709", 0, ExportOptions(look: .rec709, aspect: nil, position: 0.5, longSide: 1920)))
        jobs.append(("scope709", 0, ExportOptions(look: .rec709, aspect: .scope, position: 0.75, longSide: nil)))
        jobs.append(("log", 0, ExportOptions(look: .log, aspect: .wide, position: 0.5, longSide: 1920)))
        jobs.append(("lut", 0, ExportOptions(look: .lut, aspect: nil, position: 0.5, longSide: 1920)))
        jobs.append(("log1_709", 1, ExportOptions(look: .rec709, aspect: nil, position: 0.5, longSide: 1920)))
        jobs.append(("portrait709", 2, ExportOptions(look: .rec709, aspect: .vertical, position: 0.5, longSide: 1920)))
        if let matrix = FilmLook.named("Matrix") {
            jobs.append(("matrix", 0, ExportOptions(look: .film(matrix), aspect: nil, position: 0.5, longSide: 1920)))
            jobs.append(("matrix_log1", 1, ExportOptions(look: .film(matrix), aspect: nil, position: 0.5, longSide: 1920)))
            jobs.append(("matrix_pul", 0, ExportOptions(look: .film(matrix), aspect: nil, position: 0.5, longSide: 1920,
                                                        strength: 0.5)))
        }
        // Obrací hodnoty, takže se pozná, že se LUT opravdu použil.
        let negative = "LUT_3D_SIZE 2\n1 1 1\n0 1 1\n1 0 1\n0 0 1\n1 1 0\n0 1 0\n1 0 0\n0 0 0"

        var lines: [String] = []
        for (name, index, options) in jobs {
            guard index < clips.count else {
                lines.append("\(name): CHYBA: chybí klip")
                continue
            }
            do {
                let start = Date()
                let result = try await VideoExporter.export(clips[index], options: options, lut: CubeLUT(text: negative))
                try files.moveItem(at: result, to: folder.appendingPathComponent(name + ".mov"))
                lines.append(String(format: "%@: %@ za %.1f s", name, result.lastPathComponent, Date().timeIntervalSince(start)))
            } catch {
                lines.append("\(name): CHYBA: \(error.localizedDescription)")
            }
        }
        lines.append("KONEC EXPORTU")
        try? lines.joined(separator: "\n").write(to: documents.appendingPathComponent("export.txt"),
                                                 atomically: true, encoding: .utf8)
    }
}
#endif
