import AVFoundation
import SwiftUI
import UIKit

struct ClipSettings {
    var fps = 24
    var seconds = 5
    var codec = ClipCodec.hevc
    var size = OutputSize.uhd
    var target = LogTarget.appleLog2
}

/// Stav jednoho natáčení. Mění se jen na frontě `work`.
private final class ClipRun {
    let settings: ClipSettings
    let rotation: CGFloat
    let audioSettings: [String: Any]?
    var recorder: ClipRecorder?
    var readyAt = CMTime.zero
    var start: CMTime?
    var lastIndex = -1
    var repeated = 0  // stejný snímek podruhé nebo pozdě doručený
    var gpuBusy = 0
    var gpuTimes: [Double] = []
    var error: Error?
    var notes: [String] = []
    private var onEnd: (() -> Void)?

    init(settings: ClipSettings, rotation: CGFloat, audioSettings: [String: Any]?) {
        self.settings = settings
        self.rotation = rotation
        self.audioSettings = audioSettings
    }

    func whenEnded(_ action: @escaping () -> Void) { onEnd = action }

    func end(_ error: Error? = nil) {
        if self.error == nil { self.error = error }
        onEnd?()
        onEnd = nil
    }
}

final class CameraController: NSObject, ObservableObject {
    // Čte a mění se jen na hlavním vlákně.
    @Published var status = "Spouštím kameru…"
    @Published var isReady = false
    @Published var isBusy = false
    @Published var report: [String] = []
    @Published var reportURL: URL?
    @Published var clipURL: URL?
    @Published var settings = ClipSettings()
    @Published var codecs: [ClipCodec] = [.hevc]
    @Published var exposureBias: Float = 0

    let session = AVCaptureSession()

    private let streamer = RawStreamer()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let work = DispatchQueue(label: "raw.work", qos: .userInitiated)
    private let writing = DispatchQueue(label: "clip.writing", qos: .userInitiated)
    private let gpuSlots = DispatchSemaphore(value: 3)
    private let gpuGroup = DispatchGroup()

    private var camera: AVCaptureDevice?           // sessionQueue
    private var rawFormat: OSType = 0              // nastaví se jednou při startu
    private var processor: RawProcessor?           // work
    private var audioTarget: ClipRecorder?         // writing
    private var bestMode = CaptureMode.all[1]      // hlavní vlákno
    private var started = false                    // hlavní vlákno

    // MARK: Start

    func start() {
        guard !started else { return }
        started = true
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                self.say("Aplikace nemá přístup ke kameře. Povol ho v Nastavení.")
                return
            }
            let microphone = await AVCaptureDevice.requestAccess(for: .audio)
            do {
                let lines = try await self.trySession { try self.configure(microphone: microphone) }
                let available = ClipCodec.allCases.filter { $0.isAvailable }
                let codecLine = "Kodeky: " + available.map { $0.rawValue }.joined(separator: ", ")
                self.ui {
                    self.codecs = available.isEmpty ? [.hevc] : available
                    self.isReady = true
                    self.status = "Připraveno. Začni měřením RAW."
                    self.addToReport(lines + [codecLine])
                }
            } catch {
                self.ui {
                    self.status = error.localizedDescription
                    self.addToReport(Self.phoneInfo() + ["CHYBA: \(error.localizedDescription)"])
                }
            }
        }
    }

    private func configure(microphone: Bool) throws -> [String] {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw SimpleError("Zadní kamera nenalezena")
        }
        let input = try AVCaptureDeviceInput(device: device)
        var hasAudio = false
        try changeSession {
            self.session.sessionPreset = .photo
            if self.session.canAddInput(input) { self.session.addInput(input) }
            if self.session.canAddOutput(self.streamer.photoOutput) {
                self.session.addOutput(self.streamer.photoOutput)
            }
            if self.session.canAddOutput(self.streamer.videoOutput) {
                self.session.addOutput(self.streamer.videoOutput)
            }
            if microphone, let mic = AVCaptureDevice.default(for: .audio),
               let micInput = try? AVCaptureDeviceInput(device: mic),
               self.session.canAddInput(micInput), self.session.canAddOutput(self.audioOutput) {
                self.session.addInput(micInput)
                self.session.addOutput(self.audioOutput)
                self.audioOutput.setSampleBufferDelegate(self, queue: self.writing)
                hasAudio = true
            }
        }
        session.startRunning()
        camera = device
        streamer.clock = session.synchronizationClock

        let formats = streamer.photoOutput.availableRawPhotoPixelFormatTypes
        guard let format = formats.first(where: { RawProcessor.redPosition($0) != nil }) else {
            let offered = formats.isEmpty ? "žádná" : formats.map { Self.code($0) }.joined(separator: ", ")
            throw SimpleError("Tento iPhone nenabízí Bayer RAW. Nabídka: \(offered)")
        }
        rawFormat = format
        let processor = try RawProcessor()
        work.sync { self.processor = processor }

        let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let zsl = Self.yes(streamer.photoOutput.isZeroShutterLagSupported)
        let responsive = Self.yes(streamer.photoOutput.isResponsiveCaptureSupported)
        return Self.phoneInfo() + [
            "RAW formáty: " + formats.map { Self.code($0) }.joined(separator: ", "),
            "Formát kamery: \(size.width)x\(size.height), max \(Int(Self.maxFPS(device))) fps",
            "Zero shutter lag: \(zsl), responsive: \(responsive)",
            "Zvuk: " + Self.yes(hasAudio),
        ]
    }

    // MARK: Měření RAW

    func runBenchmark() {
        guard isReady, !isBusy else { return }
        isBusy = true
        Task {
            var lines = ["", "— MĚŘENÍ RAW (cíl 30 fps, 5 s na režim) —"]
            var best: (mode: CaptureMode, fps: Double)?
            for mode in CaptureMode.all {
                self.say("Měřím: \(mode.name)…")
                do {
                    let supported = try await self.trySession { try self.prepare(mode: mode, fps: 30) }
                    guard supported else {
                        lines.append("\(mode.name): iPhone nepodporuje")
                        continue
                    }
                    await Self.pause(0.7)
                    self.streamer.start(mode: mode, pixelFormat: self.rawFormat, onPhoto: nil)
                    await Self.pause(5)
                    let stats = await self.stopStreamer()
                    lines.append("\(mode.name): " + String(format: "%.1f RAW/s", stats.uniqueFPS))
                    lines.append(contentsOf: Self.describe(stats))
                    if stats.uniqueFPS > (best?.fps ?? 0) { best = (mode, stats.uniqueFPS) }
                } catch {
                    lines.append("\(mode.name): CHYBA \(error.localizedDescription)")
                }
            }
            await self.releaseCamera()
            lines.append("Teplota telefonu: \(Self.thermal())")
            if let best { lines.append("Nejlepší: \(best.mode.name)") }
            let result = best
            let text = lines
            self.ui {
                if let result {
                    self.bestMode = result.mode
                    self.status = String(format: "Hotovo: %.1f RAW snímků/s (%@)", result.fps, result.mode.name)
                } else {
                    self.status = "Nepřišly žádné RAW snímky. Pošli report."
                }
                self.addToReport(text)
                self.isBusy = false
            }
        }
    }

    // MARK: Natáčení

    func recordClip() {
        guard isReady, !isBusy else { return }
        isBusy = true
        let settings = self.settings
        let mode = bestMode
        let rotation = Self.rotation(for: UIDevice.current.orientation)
        Task {
            let title = "\(settings.target.rawValue), \(settings.codec.rawValue), \(settings.size.rawValue)"
            var lines = ["", "— KLIP: \(title), \(settings.fps) fps, \(settings.seconds) s —", "Režim: \(mode.name)"]
            do {
                try Self.checkFreeSpace(settings)
                let supported = try await self.trySession { try self.prepare(mode: mode, fps: settings.fps) }
                guard supported else {
                    throw SimpleError("Režim \(mode.name) iPhone nepodporuje. Spusť nejdřív měření.")
                }
                let audio: [String: Any]? = await self.onSession {
                    guard self.session.outputs.contains(self.audioOutput) else { return nil }
                    return self.audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov)
                }
                await Self.pause(0.7)
                self.say("Natáčím…")
                let run = ClipRun(settings: settings, rotation: rotation, audioSettings: audio)
                await self.stream(run, mode: mode)
                let stats = await self.stopStreamer()
                self.say("Dokončuji soubor…")
                lines += await self.summary(run, stats: stats)
                let url = try await self.finish(run)
                await self.releaseCamera()
                let written = self.writing.sync { run.recorder.map { ($0.written, $0.filled, $0.rejected, $0.audioBuffers) } }
                if let written {
                    lines.append("Zapsáno \(written.0) snímků, doplněno opakováním \(written.1)")
                    lines.append("Enkodér nestíhal \(written.2)x, zvukových bloků \(written.3)")
                }
                lines += await LogTags.readBack(url)
                if !LogTags.canTag(settings.target) {
                    lines.append("Pozor: Log 2 jde označit až od iOS 26. V editoru nastav barvy ručně.")
                }
                let text = lines
                self.ui {
                    self.clipURL = url
                    self.status = "Klip hotový: \(written?.0 ?? 0) skutečných snímků z \(settings.fps * settings.seconds)"
                    self.addToReport(text)
                    self.isBusy = false
                }
            } catch {
                await self.releaseCamera()
                let text = lines + ["CHYBA: \(error.localizedDescription)"]
                self.ui {
                    self.status = error.localizedDescription
                    self.addToReport(text)
                    self.isBusy = false
                }
            }
        }
    }

    /// Běží, dokud klip nemá plnou délku, nenastane chyba nebo nevyprší čas.
    private func stream(_ run: ClipRun, mode: CaptureMode) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            work.async {
                run.whenEnded { done.resume() }
                self.streamer.start(mode: mode, pixelFormat: self.rawFormat) { photo in
                    self.work.async { self.handle(photo, run) }
                }
                self.work.asyncAfter(deadline: .now() + 6) {
                    if run.start == nil { run.end(SimpleError("Nepřišel žádný RAW snímek")) }
                }
                self.work.asyncAfter(deadline: .now() + 6 + Double(run.settings.seconds) * 2) { run.end() }
            }
        }
    }

    private func handle(_ photo: AVCapturePhoto, _ run: ClipRun) {
        guard run.error == nil, let processor, let raw = photo.pixelBuffer else { return }
        let time = photo.timestamp

        guard let recorder = run.recorder else {
            // První snímek jen nastaví barvy a soubor. Do klipu nejde.
            do {
                try setUp(run, photo: photo, raw: raw, processor: processor)
                run.readyAt = CMClockGetTime(session.synchronizationClock ?? CMClockGetHostTimeClock())
            } catch {
                run.end(error)
            }
            return
        }
        if run.start == nil {
            guard time > run.readyAt else { return } // zdržené snímky z doby přípravy
            run.start = time
        }
        guard let start = run.start else { return }

        let index = Int(((time - start).seconds * Double(run.settings.fps)).rounded())
        guard index > run.lastIndex else {
            run.repeated += 1
            return
        }
        guard index < run.settings.fps * run.settings.seconds else {
            run.end()
            return
        }
        guard gpuSlots.wait(timeout: .now()) == .success else {
            run.gpuBusy += 1
            return
        }
        guard let output = recorder.makeBuffer() else {
            gpuSlots.signal()
            run.gpuBusy += 1
            return
        }
        run.lastIndex = index
        gpuGroup.enter()
        do {
            try processor.process(raw: raw, into: output) { error, milliseconds in
                self.work.async {
                    run.gpuTimes.append(milliseconds)
                    if let error { run.end(error) }
                }
                self.writing.async {
                    if error == nil { recorder.append(output, index: index, start: start) }
                    self.gpuSlots.signal()
                    self.gpuGroup.leave()
                }
            }
        } catch {
            gpuSlots.signal()
            gpuGroup.leave()
            run.end(error)
        }
    }

    private func setUp(_ run: ClipRun, photo: AVCapturePhoto, raw: CVPixelBuffer, processor: RawProcessor) throws {
        let settings = run.settings
        let info = RawMetadata.parse(photo.metadata)
        try processor.configure(raw: raw, info: info, target: settings.target, size: settings.size,
                                subsampled420: settings.codec.is420)
        let rawWidth = CVPixelBufferGetWidth(raw), rawHeight = CVPixelBufferGetHeight(raw)
        let (width, height) = settings.size.dimensions(rawWidth: rawWidth, rawHeight: rawHeight)

        run.notes.append("RAW: \(rawWidth)x\(rawHeight), výstup \(width)x\(height)")
        if let range = RawProcessor.valueRange(raw) {
            run.notes.append("Hodnoty v RAW: \(range.low) až \(range.high)")
            if Double(range.high) > info.whiteLevel * 1.02 {
                run.notes.append("POZOR: data jsou nad bílou z metadat")
            }
        }
        if !info.missing.isEmpty {
            run.notes.append("V metadatech chybí: " + info.missing.joined(separator: ", "))
        }
        if let white = ColorScience.solveWhite(info) {
            run.notes.append(String(format: "Bílá scény: %.0f K", ColorScience.temperature(of: white.xy)))
        } else {
            run.notes.append("POZOR: barevná matice nejde spočítat, barvy budou špatně")
        }
        let dng = RawMetadata.dngDictionary(photo.metadata)
        for key in dng.keys.sorted() {
            let value = dng[key].map { "\($0)" } ?? ""
            let text = value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            run.notes.append("  \(key) = \(text.prefix(220))")
        }

        let recorder = try ClipRecorder(
            url: Self.file("RawLog-\(Self.stamp()).mov"), codec: settings.codec, target: settings.target,
            width: width, height: height, fps: settings.fps, rotation: run.rotation,
            audioSettings: run.audioSettings)
        run.recorder = recorder
        writing.async { self.audioTarget = recorder }
    }

    private func finish(_ run: ClipRun) async throws -> URL {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<URL, Error>) in
            work.async {
                self.gpuGroup.notify(queue: self.writing) {
                    self.audioTarget = nil
                    guard let recorder = run.recorder else {
                        done.resume(throwing: run.error ?? SimpleError("Nepřišel žádný RAW snímek"))
                        return
                    }
                    recorder.finish { error in
                        if let error = run.error ?? error {
                            try? FileManager.default.removeItem(at: recorder.url)
                            done.resume(throwing: error)
                        } else {
                            done.resume(returning: recorder.url)
                        }
                    }
                }
            }
        }
    }

    private func summary(_ run: ClipRun, stats: StreamStats) async -> [String] {
        await withCheckedContinuation { (done: CheckedContinuation<[String], Never>) in
            work.async {
                var lines = run.notes
                lines.append(String(format: "RAW při natáčení: %.1f/s", stats.uniqueFPS))
                lines += Self.describe(stats)
                let gpu = run.gpuTimes.sorted()
                if !gpu.isEmpty {
                    lines.append(String(format: "GPU na snímek: medián %.1f ms, nejhorší %.1f ms",
                                        gpu[gpu.count / 2], gpu[gpu.count - 1]))
                }
                let copied = self.processor?.usedCopy == true
                lines.append("Čtení RAW: " + (copied ? "přes kopii" : "napřímo"))
                lines.append("Převod nestíhal \(run.gpuBusy)x, opakované RAW \(run.repeated)x")
                lines.append("Teplota telefonu: \(Self.thermal())")
                done.resume(returning: lines)
            }
        }
    }

    // MARK: Kamera

    /// Změna nastavení session. Potvrdí se i tehdy, když uvnitř nastane výjimka.
    private func changeSession(_ action: () -> Void) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        try ObjCTry.run(action)
    }

    /// Nastaví režim a zamkne expozici, bílou a ostření. Vrátí false, když iPhone režim neumí.
    private func prepare(mode: CaptureMode, fps: Int) throws -> Bool {
        guard let camera else { throw SimpleError("Kamera neběží") }
        let output = streamer.photoOutput
        if mode.zeroShutterLag && !output.isZeroShutterLagSupported { return false }
        var supported = true
        try changeSession {
            if output.isResponsiveCaptureEnabled && !mode.responsive { output.isResponsiveCaptureEnabled = false }
            if output.isZeroShutterLagSupported { output.isZeroShutterLagEnabled = mode.zeroShutterLag }
            if mode.responsive {
                if output.isResponsiveCaptureSupported {
                    output.isResponsiveCaptureEnabled = true
                } else {
                    supported = false
                }
            }
        }
        guard supported else { return false }

        try camera.lockForConfiguration()
        defer { camera.unlockForConfiguration() }
        try ObjCTry.run {
            let rate = min(Double(fps), Self.maxFPS(camera))
            let duration = CMTime(value: 1, timescale: CMTimeScale(rate))
            camera.activeVideoMinFrameDuration = duration
            camera.activeVideoMaxFrameDuration = duration
            if camera.isExposureModeSupported(.locked) { camera.exposureMode = .locked }
            if camera.isWhiteBalanceModeSupported(.locked) { camera.whiteBalanceMode = .locked }
            if camera.isFocusModeSupported(.locked) { camera.focusMode = .locked }
        }
        return true
    }

    private func releaseCamera() async {
        await onSession { () -> Void in
            guard let camera = self.camera, (try? camera.lockForConfiguration()) != nil else { return }
            defer { camera.unlockForConfiguration() }
            if camera.isExposureModeSupported(.continuousAutoExposure) {
                camera.exposureMode = .continuousAutoExposure
            }
            if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                camera.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            if camera.isFocusModeSupported(.continuousAutoFocus) {
                camera.focusMode = .continuousAutoFocus
            }
        }
    }

    func applyExposureBias() {
        let value = exposureBias
        sessionQueue.async {
            guard let camera = self.camera, (try? camera.lockForConfiguration()) != nil else { return }
            defer { camera.unlockForConfiguration() }
            let bias = min(max(value, camera.minExposureTargetBias), camera.maxExposureTargetBias)
            camera.setExposureTargetBias(bias, completionHandler: nil)
        }
    }

    private static func maxFPS(_ device: AVCaptureDevice) -> Double {
        device.activeFormat.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 30
    }

    /// Senzor leží na šířku. Obraz se neotáčí, jen se do souboru zapíše otočení.
    private static func rotation(for orientation: UIDeviceOrientation) -> CGFloat {
        switch orientation {
        case .landscapeLeft: return 0
        case .landscapeRight: return CGFloat.pi
        case .portraitUpsideDown: return -CGFloat.pi / 2
        default: return CGFloat.pi / 2
        }
    }

    // MARK: Pomůcky

    private func ui(_ action: @escaping () -> Void) { DispatchQueue.main.async(execute: action) }
    private func say(_ text: String) { ui { self.status = text } }

    private func trySession<T>(_ action: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<T, Error>) in
            sessionQueue.async { done.resume(with: Result { try action() }) }
        }
    }

    private func onSession<T>(_ action: @escaping () -> T) async -> T {
        await withCheckedContinuation { (done: CheckedContinuation<T, Never>) in
            sessionQueue.async { done.resume(returning: action()) }
        }
    }

    private func stopStreamer() async -> StreamStats {
        await withCheckedContinuation { (done: CheckedContinuation<StreamStats, Never>) in
            streamer.stop { done.resume(returning: $0) }
        }
    }

    /// Volat na hlavním vlákně.
    private func addToReport(_ lines: [String]) {
        report += lines
        let url = Self.file("RawLog-report.txt")
        try? report.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        reportURL = url
    }

    private static func describe(_ s: StreamStats) -> [String] {
        var lines = [
            "  senzor \(s.sensorFrames), vyžádáno \(s.requested), přišlo \(s.delivered), duplicitních \(s.duplicates)",
            String(format: "  přeskočeno pro vytížení %d, nejdelší mezera %.0f ms, zpoždění %.0f ms",
                   s.skippedBusy, s.longestGapMs, s.averageLatencyMs),
        ]
        if let error = s.lastError { lines.append("  chyby: \(s.errors), poslední: \(error)") }
        return lines
    }

    private static func phoneInfo() -> [String] {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: system.machine) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        let version = ProcessInfo.processInfo.operatingSystemVersionString
        return ["RawLogTest, \(stamp())", "iPhone: \(model), iOS \(version)"]
    }

    private static func checkFreeSpace(_ settings: ClipSettings) throws {
        let needed: Int64 = settings.codec == .hevc ? 2_000_000_000 : 6_000_000_000
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values?.volumeAvailableCapacityForImportantUsage, free < needed {
            throw SimpleError("Málo místa: uvolni aspoň \(needed / 1_000_000_000) GB")
        }
    }

    private static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private static func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f.string(from: Date())
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func code(_ type: OSType) -> String {
        let shifts: [UInt32] = [24, 16, 8, 0]
        return String(decoding: shifts.map { UInt8((type >> $0) & 0xff) }, as: UTF8.self)
    }

    private static func yes(_ value: Bool) -> String { value ? "ano" : "ne" }

    private static func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "v pořádku"
        case .fair: return "zvýšená"
        case .serious: return "vysoká"
        case .critical: return "kritická"
        @unknown default: return "neznámá"
        }
    }
}

extension CameraController: AVCaptureAudioDataOutputSampleBufferDelegate {
    // Běží na frontě `writing`.
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        audioTarget?.appendAudio(sampleBuffer)
    }
}
