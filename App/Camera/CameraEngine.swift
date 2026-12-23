import AVFoundation
import CoreMotion
import Photos
import SwiftUI
import UIKit
import simd

/// Jeden záznam. Mění se jen na frontě `work`.
private final class Take {
    let settings: CameraSettings
    let rotation: CGFloat
    let audioSettings: [String: Any]?
    let group = DispatchGroup()
    var recorder: ClipRecorder?
    var readyAt = CMTime.zero
    var start: CMTime?
    var lastIndex = -1
    var missing = 0
    var gpuTimes: [Double] = []
    /// Proč se snímek zahodil: nestíhala grafika, nebo nebyl volný buffer enkodéru.
    var busyGPU = 0
    var noBuffer = 0
    var error: Error?
    var notes: [String] = []
    /// Údaje o kameře pro galerii. Měřené hodnoty se berou jen z některých snímků.
    var facts = CameraFacts()
    var nextFacts = 0
    var lensLabel: String?
    /// Jak se telefon držel. Plní a čte jen hlavní vlákno, po zastavení už se nemění.
    var hold = HoldVote()
    /// Začátek prvního snímku v hodinách telefonu, když se zapisuje gyroskop.
    var gyroStart: Double?

    init(settings: CameraSettings, rotation: CGFloat, audioSettings: [String: Any]?) {
        self.settings = settings
        self.rotation = rotation
        self.audioSettings = audioSettings
    }
}

/// Co se má s RAW snímky dělat. Kopie nastavení pro frontu `work`.
private struct Recipe {
    var profile = LogTarget.appleLog2
    var frame = FrameSize.openGate
    var white = WhiteBalance.auto
    var film = FilmTexture.off
    var denoise = false
    var fixCorners = false
    /// Vestavěná korekce rohů je změřená jen pro hlavní objektiv.
    var mainLens = false
    /// Vlastní kalibrace objektivu, má přednost před vestavěnou.
    var falloff: LensFalloff?
}

final class CameraEngine: NSObject, ObservableObject {
    enum Phase: Equatable {
        case starting, denied, ready
        case calibrating(String)
        case failed(String)
    }

    // Všechno @Published se čte a mění jen na hlavním vlákně.
    @Published private(set) var phase = Phase.starting
    @Published var settings = CameraSettings.load() {
        didSet { if settings != oldValue { settingsChanged(from: oldValue) } }
    }
    @Published private(set) var lenses: [Lens] = []
    @Published private(set) var lens: Lens? { didSet { pushRecipe() } }
    @Published private(set) var codecs: [ClipCodec] = [.hevc]
    @Published private(set) var lutName: String?
    @Published private(set) var rawSize = (width: 4032, height: 3024)

    @Published private(set) var shutter = Shutter.auto
    @Published private(set) var isoLocked: Float?      // nil = automaticky
    @Published private(set) var bias: Float = 0
    @Published private(set) var white = WhiteBalance.auto
    @Published private(set) var focus = Focus.auto
    /// Uložená místa ostrosti. Platí jen pro objektiv, na kterém vznikla.
    @Published private(set) var focusMarks: [FocusMark: Float] = [:]
    /// Kam objektiv zrovna plynule přejíždí.
    @Published private(set) var pulling: FocusMark?
    /// Názvy, délky a průběh značek. Na rozdíl od polohy platí pro všechny objektivy.
    @Published private(set) var focusStyles: [FocusMark: FocusStyle] = [:]
    /// Na kterou značku objektiv naposledy přeostřil, od ní pokračuje sekvence.
    @Published private(set) var focusAt: FocusMark?
    @Published var photosError: String?
    /// Zpráva o klipu zachráněném po pádu, zůstane na displeji do potvrzení.
    @Published var rescued: String?
    @Published var loupe = false { didSet { monitor.loupe = loupe } }

    @Published private(set) var isRecording = false
    @Published private(set) var isSaving = false
    @Published private(set) var frameCount = 0
    @Published private(set) var missingFrames = 0

    @Published private(set) var liveISO: Float = 0
    @Published private(set) var liveShutter = 0.0
    @Published private(set) var liveLens: Float = 0
    @Published private(set) var liveFPS = 0.0
    @Published private(set) var histogram: [UInt32] = []
    @Published private(set) var clipCode = 1.0
    @Published private(set) var audioLevel: Float = -80
    /// Zvuk v posledních dvou vteřinách narazil na strop.
    @Published private(set) var audioClipped = false
    /// Právě se měří šedá karta.
    @Published private(set) var measuringGrey = false
    /// Kalibrace rohů pro objektiv, který je zrovna nasazený. Nil = vestavěná nebo žádná.
    @Published private(set) var lensFalloff: LensFalloff?
    @Published private(set) var calibratingLens = false
    @Published private(set) var freeMinutes: Int?
    @Published private(set) var thermal = ProcessInfo.ThermalState.nominal
    @Published private(set) var message: String?
    @Published private(set) var report: [String] = []
    @Published private(set) var measuredFPS = UserDefaults.standard.double(forKey: "measuredFPS")
    @Published private(set) var clips: [URL] = []
    /// Názvy klipů, které už mají kopii ve Fotkách.
    @Published private(set) var savedClips = Set(UserDefaults.standard.stringArray(forKey: "savedClips") ?? [])
    @Published private(set) var savingClips: Set<String> = []
    /// Klipy (název bez přípony), ke kterým leží soubor s daty gyroskopu.
    @Published private(set) var gyroClips: Set<String> = []

    let hardware = CameraHardware()
    let monitor = MonitorFeed()
    private let lensPreview = LiveLens()
    /// Přes kameru je otevřená galerie.
    private var resting = false
    // Jen fronta `work`
    private var skipped = false
    let scopes = ScopeMaker()
    let microphone = Microphone()
    let gyro = GyroRecorder()
    let spot = SpotMeter()

    private let work = DispatchQueue(label: "raw.work", qos: .userInitiated)
    private let writing = DispatchQueue(label: "clip.writing", qos: .userInitiated)
    private let gpuSlots = DispatchSemaphore(value: RawProcessor.maxInFlight)

    // work
    private var processor: RawProcessor?
    private let probe = SensorProbe()
    private let greyMeter = GreyMeter()
    private let lensMeter = LensMeter()
    private var recipe = Recipe()
    private var take: Take?
    private var lastFrameTime = 0.0
    private var recentTimes: [Double] = []
    private var lastPublish = 0.0
    private var seenSize = (width: 4032, height: 3024)
    // writing
    private var audioTarget: ClipRecorder?
    private var audioPower: Float = -80
    private var audioClipTime = 0.0
    // hlavní vlákno
    private var mode = CaptureMode.all.first { $0.name == UserDefaults.standard.string(forKey: "captureMode") }
    private var streaming = false
    private var changes: Task<Void, Never>?
    private var timer: Timer?
    private var ticks = 0
    private var started = false
    private var audioSettings: [String: Any]?
    private var messageID = 0
    private var pullID = 0
    private var exposureTouched = Date.distantPast
    #if targetEnvironment(simulator)
    private let demo = DemoCamera()
    #endif

    /// Čeká se na ustálení obrazu, než se zamkne expozice a bílá. nil = zamčeno, nebo se nezamyká.
    private var settle: SettleWatch?
    private var recordingSince = 0.0
    /// Objektiv, na kterém se točilo před zapnutím širokého anamorfotu.
    private var beforeWide: String?
    /// Běžící záběr, kterému se sleduje držení telefonu. Jen hlavní vlákno.
    private var holding: Take?
    /// Otočení rozhraní proti senzoru po 90 stupních. Nastavuje ho náhled.
    var quarterTurns = 0 {
        didSet {
            monitor.quarterTurns = quarterTurns
            lensPreview.turns = quarterTurns
            scopes.quarterTurns = quarterTurns
        }
    }

    // MARK: Start

    func start() {
        guard !started else { return }
        started = true
        UIApplication.shared.isIdleTimerDisabled = true
        refreshClips()
        rescueClip()
        loadLUT()
        pushRecipe()
        watchSystem()
        gyro.setEnabled(settings.gyro)
        Task {
            #if targetEnvironment(simulator)
            await self.startDemo()
            #else
            await self.startCamera()
            #endif
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func startCamera() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            ui { self.phase = .denied }
            return
        }
        let microphone = await AVCaptureDevice.requestAccess(for: .audio)
        do {
            let found = CameraHardware.lenses()
            guard let first = found.first(where: { $0.label == "1×" }) ?? found.first else {
                throw SimpleError("Zadní kamera nenalezena")
            }
            let wish = await MainActor.run { MicWish(self.settings) }
            try await onSession {
                // Vybraný mikrofon musí být nastavený dřív, než se kamera rozběhne.
                if microphone, !wish.isEmpty { _ = self.microphone.apply(wish, hardware: self.hardware) }
                try self.hardware.start(lens: first, microphone: microphone, audioDelegate: self,
                                        audioQueue: self.writing)
            }
            let audio = try await onSession { () -> [String: Any]? in
                self.hardware.hasAudio
                    ? self.hardware.audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov) : nil
            }
            let description = try await onSession { self.hardware.description }
            try prepareProcessor()
            let codecs = ClipCodec.allCases.filter { $0.isAvailable }
            ui {
                self.lenses = found
                self.lens = first
                self.audioSettings = audio
                self.codecs = codecs.isEmpty ? [.hevc] : codecs
                if !self.codecs.contains(self.settings.codec) { self.settings.codec = .hevc }
                self.addToReport(Self.phoneInfo() + description
                    + ["Kodeky: " + codecs.map { $0.rawValue }.joined(separator: ", ")])
                self.calibrateIfNeeded()
            }
        } catch {
            ui {
                self.phase = .failed(error.localizedDescription)
                self.addToReport(Self.phoneInfo() + ["CHYBA: \(error.localizedDescription)"])
            }
        }
    }

    private func prepareProcessor() throws {
        guard let device = monitor.device else { throw SimpleError("Metal není k dispozici") }
        let processor = try RawProcessor(device: device)
        work.sync { self.processor = processor }
    }

    // MARK: Kalibrace

    private func calibrateIfNeeded() {
        if mode == nil {
            calibrate()
        } else {
            phase = .ready
            reconfigure()
        }
    }

    /// Vyzkouší všechny způsoby snímání a vybere nejrychlejší.
    func calibrate() {
        guard !isRecording, !isSaving else { return }
        phase = .calibrating("Měřím, co telefon zvládne…")
        enqueue {
            _ = await self.stopStream()
            var lines = ["", "— VÝKON RAW (cíl 30 fps) —"]
            var best: (mode: CaptureMode, fps: Double)?
            for (index, mode) in CaptureMode.all.enumerated() {
                self.ui { self.phase = .calibrating("Měřím snímání \(index + 1) z \(CaptureMode.all.count)…") }
                do {
                    let supported = try await self.onSession {
                        try self.hardware.setAutoExposure(bias: 0)
                        return try self.hardware.apply(mode: mode, rate: .f30)
                    }
                    guard supported else {
                        lines.append("\(mode.name): iPhone nepodporuje")
                        continue
                    }
                    await Self.pause(0.5)
                    self.hardware.streamer.start(mode: mode, pixelFormat: self.hardware.rawFormat, onFrame: nil)
                    await Self.pause(3)
                    let stats = await self.drainStreamer()
                    lines.append("\(mode.name): " + String(format: "%.1f RAW/s", stats.uniqueFPS))
                    lines += stats.lines
                    if stats.uniqueFPS > (best?.fps ?? 0) { best = (mode, stats.uniqueFPS) }
                } catch {
                    lines.append("\(mode.name): CHYBA \(error.localizedDescription)")
                }
            }
            let result = best, text = lines
            self.ui {
                self.addToReport(text)
                guard let result else {
                    self.phase = .failed("Z kamery nepřišly žádné RAW snímky. Pošli diagnostiku z Nastavení.")
                    return
                }
                self.mode = result.mode
                self.measuredFPS = result.fps
                UserDefaults.standard.set(result.mode.name, forKey: "captureMode")
                UserDefaults.standard.set(result.fps, forKey: "measuredFPS")
                self.phase = .ready
                self.reconfigure()
            }
        }
    }

    /// Varování, když telefon nedá tolik RAW snímků, kolik je nastaveno.
    var speedWarning: String? {
        guard measuredFPS > 0, measuredFPS < settings.rate.value * 0.96 else { return nil }
        return String(format: "Telefon dá jen %.0f RAW/s", measuredFPS)
    }

    // MARK: Změny nastavení

    private func settingsChanged(from old: CameraSettings) {
        settings.save()
        pushRecipe()
        if settings.gyro != old.gyro { gyro.setEnabled(settings.gyro) }
        if settings.frame != old.frame || settings.codec != old.codec || settings.rate != old.rate
            || settings.megabits != old.megabits { refreshFreeSpace() }
        if settings.mic != old.mic || settings.micBluetooth != old.micBluetooth {
            applyMicrophone()
        } else if settings.micGains != old.micGains {
            refreshMicrophone()
        }
        guard phase == .ready, !isRecording else { return }
        if settings.rate != old.rate {
            reconfigure()
        } else if settings.monitor != old.monitor {
            reconfigure(onlyStream: true)
        }
    }

    private func pushRecipe() {
        #if targetEnvironment(simulator)
        let mainLens = true
        #else
        let mainLens = lens?.device.deviceType == .builtInWideAngleCamera
        #endif
        let falloff = LensFalloffStore.load(lensKey)
        if falloff != lensFalloff { lensFalloff = falloff }
        let next = Recipe(profile: settings.profile, frame: settings.frame, white: white,
                          film: settings.lens.isOn ? .off : settings.film, // s objektivem přidá zrno až jeho náhled
                          denoise: settings.denoise, fixCorners: settings.fixCorners, mainLens: mainLens,
                          falloff: falloff)
        work.async { self.recipe = next }
        monitor.settings = settings
        lensPreview.update(settings)
        scopes.kind = settings.scope
    }

    private func enqueue(_ action: @escaping () async -> Void) {
        let previous = changes
        changes = Task {
            await previous?.value
            await action()
        }
    }

    /// Uspí kameru, dokud je přes ni otevřená galerie. Senzor ani GPU pak nehřejí a výkon zůstane pro přehrávání a export.
    func rest(_ on: Bool) {
        guard on != resting, !(on && isRecording) else { return }
        resting = on
        if on, !settings.gyro { Motion.manager.stopAccelerometerUpdates() }
        #if !targetEnvironment(simulator)
        enqueue {
            let session = self.hardware.session
            if on {
                _ = await self.stopStream()
                try? await self.onSession { if session.isRunning { session.stopRunning() } }
            } else {
                try? await self.onSession { if !session.isRunning { session.startRunning() } }
                await MainActor.run {
                    self.applyExposure()
                    self.applyWhite()
                    self.applyFocus()
                    self.startStreamIfNeeded()
                }
            }
        }
        #endif
    }

    /// Zastaví RAW, přenastaví kameru a zase spustí. Změny jdou po jedné za sebou.
    private func reconfigure(to nextLens: Lens? = nil, onlyStream: Bool = false) {
        #if targetEnvironment(simulator)
        demo.duration = settings.rate.duration.seconds
        return
        #else
        guard let mode else { return }
        let rate = settings.rate
        enqueue {
            _ = await self.stopStream()
            if !onlyStream {
                do {
                    let current = self.hardware.lens
                    do {
                        try await self.onSession {
                            if let nextLens { try self.hardware.select(nextLens) }
                        }
                    } catch {
                        if let current { try await self.onSession { try self.hardware.select(current) } }
                        self.ui { self.lens = current }
                        self.say(error.localizedDescription)
                    }
                    let supported = try await self.onSession { try self.hardware.apply(mode: mode, rate: rate) }
                    if !supported { self.say("Režim \(mode.name) tu nejde. Spusť v Nastavení měření výkonu.") }
                } catch {
                    self.say(error.localizedDescription)
                }
            }
            await MainActor.run {
                if !onlyStream {
                    self.applyExposure()
                    self.applyWhite()
                    self.applyFocus()
                }
                self.startStreamIfNeeded()
            }
        }
        #endif
    }

    private func startStreamIfNeeded() {
        guard phase == .ready, !streaming, !resting, let mode, isRecording || settings.monitor != .camera else { return }
        streaming = true
        hardware.streamer.start(
            mode: mode, pixelFormat: hardware.rawFormat,
            onFrame: { [weak self] frame in
                guard let self else { return }
                self.work.async { self.handle(frame) }
            },
            onFailure: { [weak self] text in
                self?.ui {
                    self?.streaming = false
                    self?.say(text)
                    self?.stopRecording()
                }
            })
    }

    private func stopStream() async -> StreamStats {
        let stats = await drainStreamer()
        await MainActor.run { self.streaming = false }
        return stats
    }

    /// Anamorfot má vidět víc do stran, proto se točí nejširším objektivem. Po vypnutí se vrátí ten předchozí.
    func goWide(_ on: Bool) {
        guard !isRecording, !isSaving else { return }
        if on {
            guard let widest = lenses.min(by: { $0.device.activeFormat.videoFieldOfView > $1.device.activeFormat.videoFieldOfView }),
                  widest != lens else { return }
            beforeWide = lens?.id
            select(widest)
        } else if let back = lenses.first(where: { $0.id == beforeWide }) {
            beforeWide = nil
            select(back)
        }
    }

    func select(_ next: Lens) {
        guard phase == .ready, !isRecording, next != lens else { return }
        lens = next
        endPull()
        device { self.hardware.stopPull() }
        focusMarks = [:]
        focusAt = nil
        if case .manual = focus { focus = .auto }
        reconfigure(to: next)
    }

    /// Pomůcky počítané z RAW nejdou zapnout nad běžným náhledem kamery.
    func needsRawMonitor() {
        if settings.monitor == .camera {
            settings.monitor = .rec709
            say("Náhled přepnut na Rec.709")
        }
    }

    // MARK: Expozice, bílá, ostření

    func setShutter(_ value: Shutter) {
        shutter = value
        if value == .auto { isoLocked = nil }
        applyExposure()
    }

    func setISO(_ value: Float?) {
        isoLocked = value
        if value != nil, shutter == .auto { shutter = .angle(180) }
        applyExposure()
    }

    func setBias(_ value: Float) {
        bias = value
        applyExposure()
    }

    private func applyExposure() {
        exposureTouched = Date()
        let bias = bias
        guard let seconds = shutter.seconds(rate: settings.rate) else {
            device { try self.hardware.setAutoExposure(bias: bias) }
            return
        }
        let iso = isoLocked ?? (liveISO > 0 ? liveISO : 100)
        device { try self.hardware.setManualExposure(seconds: seconds, iso: iso, bias: bias) }
    }

    /// Pevná závěrka a automatické ISO: iOS tohle samo neumí, proto se ISO dorovnává tady.
    private func followLight() {
        guard phase == .ready, isoLocked == nil, let camera = lens?.device,
              let seconds = shutter.seconds(rate: settings.rate),
              !(isRecording && settings.lockExposureOnRecord && settle == nil),
              Date().timeIntervalSince(exposureTouched) > 0.35 else { return }
        let error = camera.exposureTargetOffset // kladná = přeexponováno, korekce už je započítaná
        guard abs(error) > 0.12 else { return }
        let next = camera.iso * exp2(-error * 0.6)
        guard next > camera.activeFormat.minISO || camera.iso > camera.activeFormat.minISO * 1.01 else { return }
        exposureTouched = Date()
        let bias = bias
        device { try self.hardware.setManualExposure(seconds: seconds, iso: next, bias: bias) }
    }

    var isoRange: ClosedRange<Float> {
        guard let format = lens?.device.activeFormat else { return 50...3200 }
        return format.minISO...max(format.minISO + 1, format.maxISO)
    }

    func setWhite(_ value: WhiteBalance) {
        white = value
        applyWhite()
        pushRecipe()
    }

    private func applyWhite() {
        let white = white
        device { try self.hardware.setWhite(white) }
    }

    func setFocus(_ value: Focus) {
        focus = value
        applyFocus()
    }

    private func applyFocus() {
        endPull()
        let focus = focus
        device { try self.hardware.setFocus(focus) }
    }

    /// `point` je v souřadnicích senzoru 0 až 1.
    func focus(at point: CGPoint) {
        guard phase == .ready else { return }
        focus = .locked
        endPull()
        let moveExposure = shutter == .auto && !(isRecording && settings.lockExposureOnRecord && settle == nil)
        device { try self.hardware.focus(at: point, exposure: moveExposure) }
    }

    // MARK: Šedá karta

    /// Podle karty uprostřed obrazu nastaví bílou a ISO tak, aby vyšla neutrální a na 18 %.
    func useGreyCard() {
        guard phase == .ready, !isRecording, !isSaving, !measuringGrey else { return }
        measuringGrey = true
        needsRawMonitor() // bez RAW snímků není co měřit
        say("Měřím šedou kartu…")
        Task { @MainActor in
            let text = await self.matchGreyCard()
            self.measuringGrey = false
            if let text { self.say(text) }
        }
    }

    /// Vrátí výsledek pro uživatele, nil = měření přerušil záznam nebo změna objektivu.
    @MainActor private func matchGreyCard() async -> String? {
        let startLens = lens
        var picked: (kelvin: Double, tint: Double)?
        var left = 0.0
        // Po nastavení se měří znovu. Skutečné ISO ani základní expozice nesedí vždy přesně.
        for round in 0..<3 {
            let result = await readGreyCard()
            guard phase == .ready, !isRecording, lens == startLens else { return nil }
            guard var reading = result else { return "Z kamery nechodí RAW snímky, zkus to znovu" }
            if let problem = GreyCard.problem(reading) { return problem }

            if picked == nil {
                guard let found = GreyCard.white(reading) else {
                    return "Světlo na kartě je moc barevné, bílá se podle něj nedá nastavit"
                }
                picked = found
                setWhite(.manual(kelvin: found.kelvin, tint: found.tint))
            }

            left = reading.stopsOver
            if round > 0, abs(left) <= GreyCard.tolerance { break }
            let seconds = shutter.seconds(rate: settings.rate) ?? settings.rate.duration.seconds / 2
            if reading.iso <= 0 || reading.seconds <= 0 { // metadata expozici neuvádějí
                reading.iso = Double(liveISO > 0 ? liveISO : 100)
                reading.seconds = liveShutter > 0 ? liveShutter : seconds
            }
            let wanted = GreyCard.iso(reading, seconds: seconds)
            guard wanted.isFinite, wanted > 0 else { return "Expozice se podle karty nedá spočítat" }
            let range = isoRange
            let iso = min(max(Float(wanted), range.lowerBound), range.upperBound)
            // S automatickou závěrkou se při ručním ISO nastaví 180° stejně jako jinde.
            setISO(iso)
            left = log2(Double(iso) / wanted)
            if round < 2 { await Self.pause(0.6) }
        }
        guard let chosen = picked else { return nil }
        var text = String(format: "Šedá karta: %.0f K, odstín %+.0f, ISO %.0f", chosen.kelvin, chosen.tint,
                          Double(isoLocked ?? liveISO))
        if left > 0.15 {
            text += String(format: ". Je o %.1f EV světlejší, uber světlo nebo zkrať závěrku", left)
        } else if left < -0.15 {
            text += String(format: ". Je o %.1f EV tmavší, přidej světlo nebo prodluž závěrku", -left)
        }
        return text
    }

    // MARK: Kalibrace objektivu

    /// Kalibrace patří objektivu v konkrétním modelu telefonu.
    var lensKey: String {
        #if targetEnvironment(simulator)
        return "\(Self.phoneModel()) demo"
        #else
        return "\(Self.phoneModel()) \(lens?.id ?? "")"
        #endif
    }

    /// Jestli se rohy srovnávají: vlastní kalibrací, nebo vestavěným měřením hlavního objektivu.
    var cornersKnown: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return lensFalloff != nil || lens?.device.deviceType == .builtInWideAngleCamera
        #endif
    }

    /// Změří bílou plochu a uloží kalibraci. Nil = měření přerušil záznam nebo změna objektivu.
    @MainActor func calibrateLens() async -> FalloffResult? {
        guard phase == .ready, !isRecording, !isSaving, !calibratingLens else { return nil }
        calibratingLens = true
        defer { calibratingLens = false }
        needsRawMonitor()
        let startLens = lens, key = lensKey
        let measured = await withCheckedContinuation { (done: CheckedContinuation<(FalloffGrid?, Int), Never>) in
            work.async {
                let id = self.lensMeter.start(frames: 20) { grid, count in done.resume(returning: (grid, count)) }
                self.work.asyncAfter(deadline: .now() + 8) { self.lensMeter.giveUp(id) }
            }
        }
        guard phase == .ready, !isRecording, lens == startLens else { return nil }
        guard let grid = measured.0, measured.1 >= 6 else {
            return FalloffResult(problem: "Z kamery nechodí RAW snímky, zkus to znovu")
        }
        let frames = measured.1
        let result = await Task.detached(priority: .userInitiated) { FalloffFit.fit(grid, frames: frames) }.value
        if let falloff = result.falloff {
            LensFalloffStore.save(falloff, for: key)
            if !settings.fixCorners { settings.fixCorners = true }
            pushRecipe()
        }
        return result
    }

    func resetLensFalloff() {
        LensFalloffStore.save(nil, for: lensKey)
        pushRecipe()
    }

    /// Průměr ze čtyř nových snímků, nil = nepřišly do pěti vteřin.
    private func readGreyCard() async -> GreyReading? {
        await withCheckedContinuation { (done: CheckedContinuation<GreyReading?, Never>) in
            work.async {
                let id = self.greyMeter.start(frames: 4) { done.resume(returning: $0) }
                self.work.asyncAfter(deadline: .now() + 5) { self.greyMeter.giveUp(id) }
            }
        }
    }

    // MARK: Mikrofon

    /// Během záznamu se vstup nemění, výběr se použije až po něm.
    private func applyMicrophone() {
        #if !targetEnvironment(simulator)
        guard !isRecording, !isSaving else { return }
        let wish = MicWish(settings)
        hardware.queue.async {
            guard self.hardware.hasAudio else { return }
            if let problem = self.microphone.apply(wish, hardware: self.hardware) { self.say(problem) }
            self.refreshAudioFormat()
        }
        #endif
    }

    /// Přečte dostupné vstupy a nastaví uloženou hlasitost.
    func refreshMicrophone() {
        #if !targetEnvironment(simulator)
        guard !isRecording, !isSaving else { return }
        let wish = MicWish(settings)
        hardware.queue.async {
            guard self.hardware.hasAudio else { return }
            self.microphone.refresh(wish)
            self.refreshAudioFormat()
        }
        #endif
    }

    /// Jiný mikrofon může mít jiný počet kanálů a vzorkování. Volá se na frontě kamery.
    private func refreshAudioFormat() {
        guard let format = hardware.audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov) else { return }
        ui { self.audioSettings = format }
    }

    private func audioRouteChanged(_ note: Notification) {
        let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
        let reason = AVAudioSession.RouteChangeReason(rawValue: raw) ?? .unknown
        let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
        let plugged = reason == .newDeviceAvailable || reason == .oldDeviceUnavailable
        guard isRecording || isSaving else {
            if plugged { applyMicrophone() } else { refreshMicrophone() }
            return
        }
        guard isRecording, plugged else { return }
        let before = previous?.inputs.first?.uid
        let start = reason == .oldDeviceUnavailable ? "Mikrofon se odpojil" : "Vstup zvuku se změnil"
        hardware.queue.async {
            self.microphone.hold()
            if let before, before != AVAudioSession.sharedInstance().currentRoute.inputs.first?.uid {
                self.say("\(start), nahrává \(Microphone.currentName)")
            }
        }
    }

    // MARK: Plynulé přeostření

    /// Některé objektivy mají pevné ostření a poloha se jim nastavit nedá.
    var canSetLens: Bool {
        #if targetEnvironment(simulator)
        return true // ať jde lišta vyzkoušet i bez kamery
        #else
        return lens?.device.isLockingFocusWithCustomLensPositionSupported ?? false
        #endif
    }

    func saveFocus(_ mark: FocusMark) {
        guard canSetLens else { return }
        if let camera = lens?.device {
            focusMarks[mark] = camera.lensPosition
        } else if case .manual(let position) = focus {
            focusMarks[mark] = position
        } else {
            focusMarks[mark] = liveLens
        }
    }

    func clearFocus(_ mark: FocusMark) {
        focusMarks[mark] = nil
        if focusAt == mark { focusAt = nil }
    }

    func setFocusStyle(_ style: FocusStyle, for mark: FocusMark) {
        if focusStyles[mark] != style { focusStyles[mark] = style }
    }

    /// Přeostří s délkou a průběhem, které má značka, jinak s těmi z lišty.
    func pullFocus(to mark: FocusMark) {
        let style = focusStyles[mark] ?? FocusStyle()
        let saved = UserDefaults.standard.object(forKey: FocusPanel.secondsKey) as? Double
        pullFocus(to: mark, duration: style.seconds ?? saved ?? 2, easing: style.easing ?? FocusEasing.stored)
    }

    /// Značky v sekvenci, v pořadí A až E.
    var sequenceMarks: [FocusMark] {
        FocusSequence.marks(saved: Set(focusMarks.keys), styles: focusStyles)
    }

    /// Jeden krok sekvence: další značka po té, na které objektiv stojí. Jde i při natáčení.
    func stepSequence() {
        guard let next = FocusSequence.next(after: focusAt, in: sequenceMarks) else { return }
        pullFocus(to: next)
    }

    func pullFocus(to mark: FocusMark, duration: Double, easing: FocusEasing = .smooth) {
        guard phase == .ready, canSetLens, let target = focusMarks[mark] else { return }
        // Cíl platí hned: kdyby přejezd přerušilo přenastavení kamery, objektiv skončí na něm.
        focus = .manual(target)
        focusAt = mark
        #if targetEnvironment(simulator)
        liveLens = target
        #else
        endPull()
        pulling = mark
        let id = pullID
        device {
            self.hardware.pullFocus(to: target, duration: duration, easing: easing) { error in
                self.ui { if self.pullID == id { self.pulling = nil } }
                if let error { self.say(error.localizedDescription) }
            }
        }
        #endif
    }

    /// Přejezd v kameře ukončí sám další povel k ostření, tady se srovná jen rozhraní.
    private func endPull() {
        pullID += 1
        if pulling != nil { pulling = nil }
    }

    // MARK: Předvolby

    func preset(named name: String) -> Preset {
        Preset(name: name, settings: settings, shutter: shutter, iso: isoLocked, white: white)
    }

    func apply(_ preset: Preset) {
        guard phase == .ready, !isRecording, !isSaving else { return }
        if let value = preset.shutterValue { shutter = value }
        if let value = preset.iso { isoLocked = usableISO(value) }
        if shutter == .auto { isoLocked = nil }
        if let value = preset.whiteValue { white = value }

        // Nastavení se mění najednou, aby se kamera přestavěla nejvýš jednou.
        let old = settings
        let next = preset.settings(from: old, codecs: codecs, hasLUT: lutName != nil)
        settings = next
        pushRecipe() // bílá se musí propsat, i když se nastavení nezměnilo
        // Po změně snímkové frekvence nastaví expozici a bílou až přestavěná kamera.
        if next.rate == old.rate {
            applyExposure()
            applyWhite()
        }

        var text = "Předvolba \(preset.name)"
        if let codec = preset.codec, codec != next.codec {
            text += ". \(codec.rawValue) tu není, kodek je \(next.codec.rawValue)"
        }
        if preset.monitor == .lut, next.monitor != .lut { text += ". Chybí LUT, náhled je \(next.monitor.rawValue)" }
        say(text)
    }

    /// Je kamera právě nastavená přesně podle předvolby?
    func matches(_ preset: Preset) -> Bool {
        guard preset.settings(from: settings, codecs: codecs, hasLUT: lutName != nil) == settings else { return false }
        if let value = preset.shutterValue, value != shutter { return false }
        if let value = preset.iso, usableISO(value) != isoLocked { return false }
        if let value = preset.whiteValue, value != white { return false }
        return true
    }

    /// ISO z předvolby v mezích současného objektivu. Nula znamená automatiku.
    private func usableISO(_ value: Float) -> Float? {
        guard value > 0 else { return nil }
        let range = isoRange
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private func device(_ action: @escaping () throws -> Void) {
        #if !targetEnvironment(simulator)
        hardware.queue.async {
            do { try action() } catch { self.say(error.localizedDescription) }
        }
        #endif
    }

    // MARK: Záznam

    func toggleRecording() { isRecording ? stopRecording() : startRecording() }

    func startRecording() {
        guard phase == .ready, !isRecording, !isSaving, !resting else { return }
        refreshFreeSpace()
        if let freeMinutes, freeMinutes < 1 {
            say("Málo místa v telefonu")
            return
        }
        isRecording = true
        frameCount = 0
        missingFrames = 0
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        settle = settings.lockExposureOnRecord || (settings.lockWhiteOnRecord && white == .auto) ? SettleWatch() : nil
        recordingSince = CACurrentMediaTime()
        lockWhenSettled()
        startStreamIfNeeded()

        let next = Take(settings: settings, rotation: CGFloat(quarterTurns) * .pi / 2,
                        audioSettings: settings.recordAudio ? audioSettings : nil)
        next.lensLabel = lens?.label
        holding = next
        watchHold()
        work.async { self.take = next }
        work.asyncAfter(deadline: .now() + 6) {
            if self.take === next, next.start == nil { self.fail(next, SimpleError("Z kamery nechodí RAW snímky")) }
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        isSaving = true
        settle = nil
        holding = nil
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        // Dopsání souboru musí doběhnout, i když uživatel aplikaci zrovna zavře.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Uložení klipu")
        work.async {
            guard let take = self.take else {
                self.ui {
                    self.isSaving = false
                    UIApplication.shared.endBackgroundTask(background)
                }
                return
            }
            self.take = nil
            take.group.notify(queue: self.writing) {
                self.audioTarget = nil
                guard let recorder = take.recorder else {
                    self.finished(take, error: take.error ?? SimpleError("Nepřišel žádný RAW snímek"), background)
                    return
                }
                recorder.finish { error in self.finished(take, error: error, background) }
            }
        }
    }

    /// Zamkne expozici a bílou, jakmile se obraz ustálí. Dokud se telefon zvedá ze země, ještě se čeká.
    private func lockWhenSettled() {
        guard isRecording, var watch = settle else { return }
        let gravity = Self.gravity, camera = lens?.device
        let fixed = shutter != .auto && isoLocked != nil // ručně nastavená expozice se neustaluje
        let ready = watch.ready(
            time: CACurrentMediaTime() - recordingSince, flat: gravity.map(HoldVote.isFlat) ?? false,
            adjusting: (camera?.isAdjustingExposure ?? false) || (white == .auto && camera?.isAdjustingWhiteBalance ?? false),
            off: fixed ? 0 : Double(camera?.exposureTargetOffset ?? 0),
            moving: gravity.map { abs(simd_length($0) - 1) > 0.25 } ?? false)
        settle = ready ? nil : watch
        guard ready else { return }
        if settings.lockExposureOnRecord { device { try self.hardware.lockExposure() } }
        if settings.lockWhiteOnRecord, white == .auto { device { try self.hardware.setWhite(.locked) } }
    }

    private func watchHold() {
        if let gravity = Self.gravity { holding?.hold.add(gravity) }
    }

    /// Kterým směrem táhne tíha v osách telefonu, nil = čidlo ještě neměřilo.
    private static var gravity: SIMD3<Double>? {
        Motion.manager.accelerometerData.map { SIMD3($0.acceleration.x, $0.acceleration.y, $0.acceleration.z) }
    }

    /// Klip natočený jinak, než si myslel displej, se v souboru otočí. Obrazu se to nedotkne.
    private static func straighten(_ take: Take) -> Bool {
        guard let url = take.recorder?.url, let held = take.hold.winner,
              held != Int((take.rotation / (.pi / 2)).rounded()),
              let width = take.facts.width, let height = take.facts.height else { return false }
        return MovieTurn.set(url, turns: held, width: width, height: height)
    }

    private func finished(_ take: Take, error: Error?, _ background: UIBackgroundTaskIdentifier) {
        Task {
            let stats = await withCheckedContinuation { (done: CheckedContinuation<StreamStats, Never>) in
                self.hardware.streamer.readStats { done.resume(returning: $0) }
            }
            let gyroRows = await self.finishGyro(take)
            let s = take.settings
            var lines = ["", "— KLIP \(Self.stamp()) —",
                         "\(s.profile.rawValue), \(s.codec.rawValue), \(s.frame.rawValue), \(s.rate.rawValue) fps"]
            lines += take.notes
            lines.append(String(format: "RAW: %.1f/s", stats.uniqueFPS))
            lines += stats.lines
            lines.append("Film: \(s.film.rawValue), odšumění: \(s.denoise ? "ano" : "ne"), "
                + "rohy: \(s.fixCorners ? "ano" : "ne")")
            lines.append(await self.probeSummary())
            if let gyroRows { lines.append("Gyroskop: \(gyroRows) řádků v .gcsv") }
            let gpu = take.gpuTimes.sorted()
            if !gpu.isEmpty {
                lines.append(String(format: "GPU na snímek: medián %.1f ms, nejhorší %.1f ms",
                                    gpu[gpu.count / 2], gpu[gpu.count - 1]))
            }
            var text = "Záznam se nepovedl: \(error?.localizedDescription ?? "")"
            var kept = false, moved = false
            if let recorder = take.recorder {
                lines.append("Zahozeno kvůli grafice \(take.busyGPU), kvůli bufferu \(take.noBuffer)")
                lines.append("Zapsáno \(recorder.written), zopakováno \(recorder.filled), "
                    + "enkodér nestíhal \(recorder.rejected)x, zvukových bloků \(recorder.audioBuffers)")
                if error == nil {
                    if Self.straighten(take) { lines.append("Otočení opraveno podle držení telefonu") }
                    lines += await LogTags.readBack(recorder.url)
                    kept = true
                    if s.destination == .app {
                        text = "Klip uložen do galerie"
                    } else {
                        let result = await self.addToPhotos(recorder.url, move: true)
                        text = result.text
                        moved = result.saved
                        if moved, gyroRows != nil { text += ", data gyroskopu zůstala v Souborech" }
                    }
                    if take.missing > 0 { text += ", vynechané snímky: \(take.missing)" }
                    if let problem = take.error { text += ". Záznam přerušen: \(problem.localizedDescription)" }
                } else if await ClipRescue.rescue(recorder.url) != nil {
                    kept = true
                    text = "Záznam se přerušil, zachráněná část je v galerii"
                } else {
                    try? FileManager.default.removeItem(at: recorder.url)
                    GyroLog.removeCompanions(of: recorder.url)
                }
                ClipRescue.close(recorder.url)
            }
            if let error = error ?? take.error { lines.append("CHYBA: \(error.localizedDescription)") }
            if let speed = self.lensPreview.summary { lines.append(speed) }
            lines.append("Teplota telefonu: \(Self.thermalName(ProcessInfo.processInfo.thermalState))")
            let final = lines, summary = text, clipKept = kept, inPhotos = moved
            self.ui {
                self.isSaving = false
                self.updateSlate(after: take, kept: clipKept, inPhotos: inPhotos)
                self.addToReport(final)
                self.say(summary)
                self.refreshClips()
                self.refreshFreeSpace()
                self.applyExposure()
                if self.white == .auto { self.applyWhite() }
                if self.settings.monitor == .camera { self.reconfigure(onlyStream: true) }
                self.applyMicrophone() // za záznamu se mohl mikrofon odpojit nebo vrátit
                UIApplication.shared.endBackgroundTask(background)
            }
        }
    }

    /// Natočený klip posune klapku na další pokus, nepovedený po sobě nenechá ani údaje.
    private func updateSlate(after take: Take, kept: Bool, inPhotos: Bool) {
        let slate = take.settings.slate
        guard let name = take.recorder?.url.lastPathComponent else { return }
        guard kept else {
            ClipNotes.shared.remove(name)
            return
        }
        var facts = take.facts
        facts.missing = take.missing
        facts.timecode = take.recorder?.startTimecode
        ClipNotes.shared[name].camera = facts
        if inPhotos { ClipNotes.shared[name].inPhotos = true }
        guard slate.on else { return }
        if let id = slate.shotID { ShotStore.shared.took(id, take: slate.take) }
        settings.slate.advance(past: slate.note)
    }

    private func probeSummary() async -> String {
        await withCheckedContinuation { (done: CheckedContinuation<String, Never>) in
            work.async {
                let p = self.probe
                done.resume(returning: String(format: "Strop senzoru %.3f, šum %.6f a %.8f, měření %.1f ms",
                                              p.saturation, p.noise.x, p.noise.y, p.milliseconds))
            }
        }
    }

    /// Uloží klip do Fotek. Když to nejde, zůstane v aplikaci.
    private func addToPhotos(_ url: URL, move: Bool) async -> (saved: Bool, text: String) {
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else {
            return (false, "Přístup k Fotkám není povolený. Povol ho v Nastavení iPhonu, klip je v galerii aplikace")
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = move
                options.originalFilename = url.lastPathComponent
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: options)
            }
            return (true, "Klip uložen do Fotek")
        } catch {
            return (false, "Do Fotek to nešlo, klip je v galerii aplikace")
        }
    }

    /// Zkopíruje klipy do Fotek, jeden po druhém. V aplikaci zůstanou, dokud je uživatel nesmaže.
    func saveToPhotos(_ urls: [URL]) {
        let waiting = urls.filter { !savingClips.contains($0.lastPathComponent) }
        guard !waiting.isEmpty else { return }
        savingClips.formUnion(waiting.map { $0.lastPathComponent })
        Task {
            for url in waiting {
                let result = await self.addToPhotos(url, move: false)
                self.ui {
                    self.savingClips.remove(url.lastPathComponent)
                    if result.saved {
                        self.savedClips.insert(url.lastPathComponent)
                        UserDefaults.standard.set(Array(self.savedClips), forKey: "savedClips")
                    } else {
                        self.photosError = result.text
                    }
                    self.refreshFreeSpace()
                }
            }
        }
    }

    // MARK: Zpracování snímků (fronta work)

    private func handle(_ frame: RawFrame) {
        guard let processor else { return }
        let time = frame.time.seconds
        guard time > lastFrameTime + 0.004 else { return } // stejný snímek podruhé nebo pozdě
        lastFrameTime = time
        let size = (width: CVPixelBufferGetWidth(frame.pixels), height: CVPixelBufferGetHeight(frame.pixels))
        if size != seenSize {
            seenSize = size
            ui { self.rawSize = size }
        }

        var info = RawMetadata.parse(frame.metadata)
        greyMeter.look(at: frame, info: info, saturation: probe.saturation)
        lensMeter.look(at: frame, info: info, saturation: probe.saturation)
        if case .manual(let kelvin, let tint) = recipe.white,
           let neutral = ColorScience.neutral(kelvin: kelvin, tint: tint, info: info) {
            info.neutral = neutral
        }

        let take = take
        var index = 0
        if let take {
            guard take.error == nil else { return }
            guard take.recorder != nil else {
                // První snímek jen založí soubor. Do klipu nejde.
                do {
                    try open(take, frame: frame, info: info)
                    take.readyAt = now()
                } catch {
                    fail(take, error)
                }
                return
            }
            if take.start == nil {
                guard frame.time > take.readyAt else { return } // zdržené snímky z doby přípravy
                take.start = frame.time
                startGyro(take, at: frame.time, metadata: frame.metadata)
            }
            let elapsed = (frame.time - (take.start ?? frame.time)).seconds
            index = Int((elapsed / take.settings.rate.duration.seconds).rounded())
            guard index > take.lastIndex else { return }
            if index >= take.nextFacts {
                take.nextFacts = index + 6
                take.facts.watch(frame.metadata, info: info, white: recipe.white)
            }
        }

        let exif = frame.metadata["{Exif}"] as? [String: Any]
        if let focal = (exif?["FocalLenIn35mmFilm"] as? NSNumber)?.doubleValue { lensPreview.setEquivalent(focal) }
        probe.look(at: frame.pixels, info: info, lens: exif?["LensModel"] as? String ?? "")
        // Horký telefon mimo záznam: poloviční plynulost náhledu a bez zrna. Záznamu se to netýká.
        let hot = take == nil && [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        if hot {
            skipped.toggle()
            if skipped { return }
        }
        // Při záznamu platí nastavení z jeho začátku.
        let corners = take?.settings.fixCorners ?? recipe.fixCorners
        let fixes = RawFixes(saturation: probe.saturation, noise: probe.noise,
                             corners: corners && (recipe.mainLens || recipe.falloff != nil),
                             denoise: take?.settings.denoise ?? (recipe.denoise && !hot),
                             film: take?.settings.recordedFilm ?? (hot ? .off : recipe.film), falloff: recipe.falloff)

        guard gpuSlots.wait(timeout: .now()) == .success else { // dopočítá se jako vynechaný
            take?.busyGPU += 1
            return
        }
        var output: CVPixelBuffer?
        if let take {
            output = take.recorder?.makeBuffer()
            guard output != nil else {
                take.noBuffer += 1
                gpuSlots.signal()
                return
            }
            take.group.enter()
        }
        let profile = take?.settings.profile ?? recipe.profile
        do {
            try processor.render(raw: frame.pixels, info: info, fixes: fixes, profile: profile,
                                 frame: take?.settings.frame ?? recipe.frame, output: output,
                                 is420: take?.settings.codec.is420 ?? true) { result, milliseconds in
                self.rendered(result, milliseconds, take: take, output: output, index: index, time: time)
            }
            if let take {
                take.missing += index - take.lastIndex - 1
                take.lastIndex = index
            }
        } catch {
            gpuSlots.signal()
            if let take {
                take.group.leave()
                fail(take, error)
            } else {
                say(error.localizedDescription)
            }
        }

        recentTimes.append(time)
        recentTimes.removeAll { $0 < time - 1.5 }
    }

    private func rendered(_ result: Result<MonitorFrame, Error>, _ milliseconds: Double, take: Take?,
                          output: CVPixelBuffer?, index: Int, time: Double) {
        // Obraz jde na displej rovnou, nečeká ve frontě za zpracováním dalšího snímku.
        if case .success(let frame) = result {
            // Napodobený objektiv se počítá déle než snímek, do náhledu proto přijde o chvilku později.
            let monitor = self.monitor
            if take != nil || !lensPreview.take(frame, time: time, done: { monitor.publish($0, time: 0) }) {
                monitor.publish(frame, time: time)
            }
            scopes.look(at: frame)
            spot.look(at: frame)
        }
        work.async {
            if case .success(let frame) = result {
                self.publishLive(frame)
            }
            if let take {
                if take.gpuTimes.count < 20000 { take.gpuTimes.append(milliseconds) }
                if case .failure(let error) = result { self.fail(take, error) }
            }
            let start = take?.start
            self.writing.async {
                if let take, let output, let start, case .success = result {
                    take.recorder?.append(output, index: index, start: start)
                }
                self.gpuSlots.signal()
                take?.group.leave()
            }
        }
    }

    private func open(_ take: Take, frame: RawFrame, info: RawColorInfo) throws {
        let s = take.settings
        let rawWidth = CVPixelBufferGetWidth(frame.pixels), rawHeight = CVPixelBufferGetHeight(frame.pixels)
        let (width, height) = s.frame.dimensions(rawWidth: rawWidth, rawHeight: rawHeight)
        take.notes.append("RAW \(rawWidth)x\(rawHeight), výstup \(width)x\(height)")
        if let range = RawProcessor.valueRange(frame.pixels) {
            take.notes.append("Hodnoty v RAW: \(range.low) až \(range.high)")
        }
        if !info.missing.isEmpty {
            take.notes.append("V metadatech chybí: " + info.missing.joined(separator: ", "))
        }
        if let white = ColorScience.solveWhite(info) {
            take.notes.append(String(format: "Bílá scény: %.0f K", ColorScience.temperature(of: white.xy)))
        } else {
            take.notes.append("POZOR: barevná matice nejde spočítat")
        }
        let dng = RawMetadata.dngDictionary(frame.metadata)
        for key in dng.keys.sorted() {
            let value = dng[key].map { "\($0)" } ?? ""
            let text = value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            take.notes.append("  \(key) = \(text.prefix(220))")
        }
        let recorder = try ClipRecorder.make(
            // Název je ve Fotkách vidět vždycky, proto je v něm i křivka.
            url: Self.folder.appendingPathComponent(
                ClipName.make(stamp: Self.stamp(), slate: s.slate, profile: s.profile)), codec: s.codec,
            target: s.profile, width: width, height: height, rate: s.rate, megabits: s.megabits,
            rotation: take.rotation,
            details: ClipDetails(photo: frame.metadata, summary: "\(s.profile.rawValue), \(s.codec.rawValue), "
                + "\(s.frame.rawValue) \(width)x\(height), \(s.rate.rawValue) fps"
                + (s.recordedFilm == .off ? "" : ", film: \(s.recordedFilm.rawValue)")
                + (s.squeeze.isOn ? ", nasazený anamorfot \(s.squeeze.rawValue), narovnat ve střižně" : "")),
            audioSettings: take.audioSettings, pixelAspect: s.squeeze.isOn ? s.squeeze.pixelAspect : nil)
        take.recorder = recorder
        take.facts = CameraFacts.start(s, lens: take.lensLabel, width: width, height: height, metadata: frame.metadata)
        take.facts.watch(frame.metadata, info: info, white: recipe.white)
        if s.squeeze.isOn {
            take.notes.append("Nasazený anamorfot \(s.squeeze.rawValue): značka poměru pixelu "
                + (recorder.pixelAspectTagged ? "přijata" : "nepřijata, narovnej ručně"))
        }
        // Hned, aby údaje zůstaly i klipu zachráněnému po pádu. Vzhled z náhledu pak použije galerie.
        var note = s.slate.on ? s.slate.note : ClipNote()
        if s.monitor == .film { note.look = s.look }
        note.camera = take.facts
        // Záznam je čistý, galerie rozostření, odlesky i zrno dopočítá podle poznámky.
        if s.lens != .off { note.lens = s.lens }
        if s.recordsClean { note.film = s.film.rawValue }
        let name = recorder.url.lastPathComponent, final = note
        ui { ClipNotes.shared[name] = ShotStore.shared.describe(final) }
        writing.async { self.audioTarget = recorder }
    }

    /// Pohyb se zapisuje v hodinách telefonu, snímky mají čas v hodinách session. Rozdíl se změří teď.
    private func startGyro(_ take: Take, at time: CMTime, metadata: [String: Any]) {
        guard take.settings.gyro, let url = take.recorder?.url else { return }
        let host = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        let first = time.seconds + host - now().seconds
        take.gyroStart = first
        let exif = metadata["{Exif}"] as? [String: Any]
        let focal = (exif?["FocalLenIn35mmFilm"] as? NSNumber)?.intValue
        let model = exif?["LensModel"] as? String ?? ""
        let lens = (focal.map { "\($0)mm " } ?? "") + model
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        gyro.begin(clip: url, firstFrame: first, header: GyroHeader(
            id: Self.phoneModel(), app: "RawLog \(version)", videoFile: url.lastPathComponent, lens: lens,
            start: Date(), readoutMilliseconds: nil))
    }

    /// Počet zapsaných řádků, nil = gyroskop se nezapisoval.
    private func finishGyro(_ take: Take) async -> Int? {
        guard let first = take.gyroStart else { return nil }
        let last = first + Double(take.lastIndex + 1) * take.settings.rate.duration.seconds
        return await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
            gyro.end(lastFrame: last) { done.resume(returning: $0) }
        }
    }

    private func fail(_ take: Take, _ error: Error) {
        guard take.error == nil else { return }
        take.error = error
        ui { self.stopRecording() }
    }

    private func now() -> CMTime {
        CMClockGetTime(hardware.session.synchronizationClock ?? CMClockGetHostTimeClock())
    }

    /// Nejvýš desetkrát za sekundu pošle živé hodnoty do rozhraní.
    private func publishLive(_ frame: MonitorFrame) {
        let time = CACurrentMediaTime()
        guard time - lastPublish > 0.1 else { return }
        lastPublish = time
        let fps: Double
        if let a = recentTimes.first, let b = recentTimes.last, b > a {
            fps = Double(recentTimes.count - 1) / (b - a)
        } else {
            fps = 0
        }
        let count = (take?.lastIndex ?? -1) + 1, missing = take?.missing ?? 0, recording = take != nil
        ui {
            self.liveFPS = fps
            if self.settings.scope == .histogram { self.histogram = frame.histogram }
            self.clipCode = ColorScience.encodeAppleLog(frame.clip)
            if recording, self.isRecording {
                self.frameCount = count
                self.missingFrames = missing
            }
        }
    }

    // MARK: Pravidelné úkoly

    private func tick() {
        ticks += 1
        if let camera = lens?.device {
            liveISO = camera.iso
            liveShutter = camera.exposureDuration.seconds
            liveLens = camera.lensPosition
        }
        followLight()
        // Stačí pár měření za vteřinu, zápis gyroskopu si je případně zrychlí sám.
        if !resting, Motion.manager.isAccelerometerAvailable, !Motion.manager.isAccelerometerActive {
            Motion.manager.accelerometerUpdateInterval = 0.1
            Motion.manager.startAccelerometerUpdates()
        }
        lockWhenSettled()
        watchHold()
        writing.async {
            let power = self.audioPower
            let clipped = CACurrentMediaTime() - self.audioClipTime < 2
            self.ui {
                if self.audioLevel != power { self.audioLevel = power }
                if self.audioClipped != clipped { self.audioClipped = clipped }
            }
        }
        let heat = ProcessInfo.processInfo.thermalState
        if heat != thermal { thermal = heat }
        if ticks % 25 == 0 {
            refreshFreeSpace()
            if isRecording, let freeMinutes, freeMinutes < 1 {
                stopRecording()
                say("Došlo místo, záznam ukončen")
            }
        }
    }

    private func watchSystem() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) {
            [weak self] _ in self?.stopRecording()
        }
        center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: nil, queue: .main) {
            [weak self] note in
            self?.stopRecording()
            let reason = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            if reason != AVCaptureSession.InterruptionReason.videoDeviceNotAvailableInBackground.rawValue {
                self?.say("Kamera nebo mikrofon jsou teď obsazené jinou aplikací")
            }
        }
        center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: nil, queue: .main) {
            [weak self] _ in
            self?.applyMicrophone() // hovor mohl nastavení zvuku změnit
            self?.reconfigure()
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) {
            [weak self] note in self?.audioRouteChanged(note)
        }
        center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: nil, queue: .main) {
            [weak self] note in
            guard let self else { return }
            self.stopRecording()
            self.addToReport(["Chyba kamery: \(note.userInfo?[AVCaptureSessionErrorKey] ?? "neznámá")"])
            self.hardware.queue.async {
                self.hardware.session.startRunning()
                self.ui { self.reconfigure() }
            }
        }
    }

    private func refreshFreeSpace() {
        let values = try? Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else { return }
        let size = settings.frame.dimensions(rawWidth: rawSize.width, rawHeight: rawSize.height)
        let rate = settings.codec.megabits(width: size.width, height: size.height, rate: settings.rate,
                                           hevc: settings.megabits)
        // Jeden gigabajt zůstane telefonu.
        freeMinutes = max(0, Int((Double(free) - 1e9) * 8 / (rate * 1e6) / 60))
    }

    // MARK: Klipy, LUT a diagnostika

    /// Po pádu nebo vybité baterii dokončí poslední klip a nechá ho v galerii.
    private func rescueClip() {
        guard let url = ClipRescue.unfinished(in: Self.folder) else { return }
        Task {
            let length = await ClipRescue.rescue(url)
            var lines = ["", "— ZÁCHRANA \(url.lastPathComponent) —"]
            if let length {
                lines.append(String(format: "Zachráněno %.1f s", length))
                lines += await LogTags.readBack(url)
            } else {
                lines.append("V souboru nic čitelného není")
            }
            let final = lines
            var found: String?
            if length != nil { found = await TimecodeTrack.read(url) }
            let timecode = found
            var text = "Minulé natáčení se přerušilo hned na začátku, klip se zachránit nepodařilo."
            if let length {
                let time = String(format: "%d:%02d", Int(length) / 60, Int(length) % 60)
                text = "Minulé natáčení se přerušilo. Klip je zachráněný v galerii, má \(time)."
            }
            let summary = text
            self.ui {
                // Nečitelný soubor se nemaže, o tom ať rozhodne člověk.
                ClipRescue.close(url)
                self.rescued = summary
                if length != nil { self.settings.slate.advance(past: ClipNotes.shared[url.lastPathComponent]) }
                if let timecode, ClipNotes.shared[url.lastPathComponent].camera != nil {
                    ClipNotes.shared[url.lastPathComponent].camera?.timecode = timecode
                }
                self.addToReport(final)
                self.refreshClips()
            }
        }
    }

    func refreshClips() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        // Řadí se podle času v názvu, klapka před ním by pořadí zpřeházela.
        clips = files.filter { $0.pathExtension == "mov" }
            .sorted { ClipName.sortKey($0.lastPathComponent) > ClipName.sortKey($1.lastPathComponent) }
        let withGyro = Set(files.filter { $0.pathExtension == GyroLog.fileExtension }
            .map { $0.deletingPathExtension().lastPathComponent })
        if withGyro != gyroClips { gyroClips = withGyro }
    }

    /// Klip a soubory, které k němu patří, třeba data gyroskopu. Sdílí se spolu.
    func files(of clip: URL) -> [URL] {
        gyroClips.contains(clip.deletingPathExtension().lastPathComponent) ? [clip, GyroLog.file(for: clip)] : [clip]
    }

    func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        GyroLog.removeCompanions(of: url)
        savedClips.remove(url.lastPathComponent)
        ClipNotes.shared.remove(url.lastPathComponent)
        UserDefaults.standard.set(Array(savedClips), forKey: "savedClips")
        refreshClips()
        refreshFreeSpace()
    }

    private static var lutFile: URL { folder.appendingPathComponent("nahled.cube") }

    func importLUT(_ url: URL) {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            try monitor.setLUT(CubeLUT(text: text))
            try text.write(to: Self.lutFile, atomically: true, encoding: .utf8)
            lutName = url.deletingPathExtension().lastPathComponent
            UserDefaults.standard.set(lutName, forKey: "lutName")
            settings.monitor = .lut
        } catch {
            say("LUT nejde načíst: \(error.localizedDescription)")
        }
    }

    private func loadLUT() {
        guard let text = try? String(contentsOf: Self.lutFile, encoding: .utf8),
              let lut = try? CubeLUT(text: text), (try? monitor.setLUT(lut)) != nil else {
            if settings.monitor == .lut { settings.monitor = .rec709 }
            return
        }
        lutName = UserDefaults.standard.string(forKey: "lutName") ?? "LUT"
    }

    var reportURL: URL { Self.folder.appendingPathComponent("RawLog-diagnostika.txt") }

    private func addToReport(_ lines: [String]) {
        report = Array((report + lines).suffix(600))
        try? report.joined(separator: "\n").write(to: reportURL, atomically: true, encoding: .utf8)
    }

    // MARK: Ukázka pro simulátor

    #if targetEnvironment(simulator)
    private func startDemo() async {
        do {
            try prepareProcessor()
        } catch {
            ui { self.phase = .failed(error.localizedDescription) }
            return
        }
        let codecs = ClipCodec.allCases.filter { $0.isAvailable }
        let metal = monitor.device?.name ?? "?"
        ui {
            self.codecs = codecs.isEmpty ? [.hevc] : codecs
            self.addToReport(Self.phoneInfo() + ["SIMULÁTOR, GPU: \(metal)",
                                                 "Kodeky: " + codecs.map { $0.rawValue }.joined(separator: ", ")])
            self.phase = .ready
            self.streaming = true
            self.measuredFPS = 30
            DemoScript.run(self)
        }
        demo.duration = settings.rate.duration.seconds
        demo.start { frame in self.work.async { self.handle(frame) } }
    }
    #endif

    // MARK: Pomůcky

    func say(_ text: String) {
        ui {
            self.messageID += 1
            let id = self.messageID
            self.message = text
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                if self.messageID == id { self.message = nil }
            }
        }
    }

    private func ui(_ action: @escaping () -> Void) { DispatchQueue.main.async(execute: action) }

    private func onSession<T>(_ action: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<T, Error>) in
            hardware.queue.async { done.resume(with: Result { try action() }) }
        }
    }

    private func drainStreamer() async -> StreamStats {
        await withCheckedContinuation { (done: CheckedContinuation<StreamStats, Never>) in
            hardware.streamer.stop { done.resume(returning: $0) }
        }
    }

    private static func phoneInfo() -> [String] {
        ["RawLog, \(stamp())", "iPhone: \(phoneModel()), iOS \(ProcessInfo.processInfo.operatingSystemVersionString)"]
    }

    /// Označení modelu, třeba iPhone16,1.
    static func phoneModel() -> String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: system.machine) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    private static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f.string(from: Date())
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "v pořádku"
        case .fair: return "zvýšená"
        case .serious: return "vysoká"
        case .critical: return "kritická"
        @unknown default: return "neznámá"
        }
    }
}

extension CameraEngine: AVCaptureAudioDataOutputSampleBufferDelegate {
    // Běží na frontě `writing`.
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        audioPower = connection.audioChannels.map { $0.averagePowerLevel }.max() ?? -80
        let peak = connection.audioChannels.map { $0.peakHoldLevel }.max() ?? -80
        if peak > -0.3 { audioClipTime = CACurrentMediaTime() }
        audioTarget?.appendAudio(sampleBuffer)
    }
}
