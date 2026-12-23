import AVFoundation
import VideoToolbox

/// Do čeho se export ukládá.
enum ExportCodec: String, CaseIterable, Identifiable {
    case hevc = "HEVC"
    case proRes = "ProRes 422 HQ"

    var id: String { rawValue }
}

struct ExportOptions: Equatable {
    var look = GalleryLook.rec709
    /// nil = celý obraz
    var aspect: GuideAspect?
    /// Kde výřez leží na ose, která má místo: 0 vlevo nebo nahoře, 1 vpravo nebo dole.
    var position = 0.5
    /// Delší strana výsledku, nil = velikost výřezu. Nikdy se nezvětšuje.
    var longSide: Int?
    /// Síla vzhledu, 1 = celý.
    var strength = 1.0
    var codec = ExportCodec.hevc
    /// Barevné korekce klipu. Do logu se nezapíšou, ten je pro další úpravy.
    var grade = ClipGrade.none
    /// Napodobený objektiv a textura filmu, nil = obraz tak, jak se natočil.
    var lens: LensRecipe?
    /// Od kdy do kdy v sekundách, nil = celý klip.
    var range: ClosedRange<Double>?
    /// Popisek pro denní práce.
    var burnIn: BurnIn?

    /// Všechno, co si klip pamatuje z přehrávače.
    mutating func take(_ note: ClipNote) {
        grade = note.grade ?? .none
        let recipe = LensRecipe(note)
        lens = recipe.isNeeded ? recipe : nil
        if note.trimStart != nil || note.trimEnd != nil {
            let start = max(note.trimStart ?? 0, 0)
            range = start...max(note.trimEnd ?? .greatestFiniteMagnitude, start)
        }
    }
}

/// Rozměry exportu. Všechno je v pixelech vzpřímeného obrazu a sudé, jak to chce 4:2:0.
struct ExportFrame: Equatable {
    enum Axis { case none, horizontal, vertical }

    let x: Int
    let y: Int
    let cropWidth: Int
    let cropHeight: Int
    let width: Int
    let height: Int
    /// Kterým směrem jde výřezem hýbat.
    let axis: Axis

    var crop: CGRect { CGRect(x: x, y: y, width: cropWidth, height: cropHeight) }

    init(clip: ClipSource, options: ExportOptions) {
        self.init(uprightWidth: clip.uprightWidth, uprightHeight: clip.uprightHeight, options: options)
    }

    init(uprightWidth: Int, uprightHeight: Int, options: ExportOptions) {
        let fullWidth = uprightWidth & ~1, fullHeight = uprightHeight & ~1
        var w = fullWidth, h = fullHeight
        if let aspect = options.aspect {
            let fit = aspect.fit(width: Double(fullWidth), height: Double(fullHeight))
            w = Self.even(fit.width, limit: fullWidth)
            h = Self.even(fit.height, limit: fullHeight)
        }
        let place = min(max(options.position, 0), 1)
        let freeX = fullWidth - w, freeY = fullHeight - h
        x = Self.even(Double(freeX) * place, limit: freeX, least: 0)
        y = Self.even(Double(freeY) * place, limit: freeY, least: 0)
        axis = freeX > 0 ? .horizontal : freeY > 0 ? .vertical : .none
        cropWidth = w
        cropHeight = h

        let long = max(w, h)
        if let wanted = options.longSide, wanted < long {
            let scale = Double(wanted) / Double(long)
            width = Self.even(Double(w) * scale, limit: w)
            height = Self.even(Double(h) * scale, limit: h)
        } else {
            width = w
            height = h
        }
    }

    /// Nejbližší sudé číslo, nejvýš `limit` (ten je vždycky sudý).
    private static func even(_ value: Double, limit: Int, least: Int = 2) -> Int {
        let nearest = Int((value / 2).rounded()) * 2
        return min(max(nearest, least), limit)
    }
}

/// Export hotového videa bez jakéhokoli rozhraní.
enum VideoExporter {
    /// Vyrobí HEVC soubor v dočasné složce a vrátí jeho adresu. Zrušením úlohy se export zastaví.
    /// Po chybě ani po zrušení nic nezůstane. `lut` stačí vyplnit, když se nemá použít ten z aplikace.
    static func export(_ url: URL, options: ExportOptions, lut: CubeLUT? = nil,
                       progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let clip = try await ClipSource.load(url)
        let frame = ExportFrame(clip: clip, options: options)
        try checkSpace(estimatedBytes(clip: clip, frame: frame, options: options))
        var cube = lut
        if options.look == .lut, cube == nil { cube = try await GalleryLUT.load() }

        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw SimpleError("V souboru není obraz")
        }
        var range = try await video.load(.timeRange)
        if let wanted = options.range {
            let part = CMTimeRange(start: CMTime(seconds: wanted.lowerBound, preferredTimescale: 60000),
                                   end: CMTime(seconds: min(wanted.upperBound, 86400), preferredTimescale: 60000))
            let shared = range.intersection(part)
            guard shared.duration.seconds > 0.01 else { throw SimpleError("Vybraná část klipu je prázdná") }
            range = shared
        }
        // Popis v originálu mluví o logu, do hotového videa nepatří. Datum natočení ano.
        let allFileItems: [AVMetadataItem] = (try? await asset.load(.metadata)) ?? []
        let fileItems = allFileItems.filter { item in
            item.keySpace == .quickTimeMetadata && item.identifier != .quickTimeMetadataDescription
        }
        let allVideoItems: [AVMetadataItem] = (try? await video.load(.metadata)) ?? []
        let videoItems = allVideoItems.filter { $0.keySpace == .quickTimeMetadata }
        var sound: [(track: AVAssetTrack, format: CMFormatDescription)] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            if let format = try await track.load(.formatDescriptions).first { sound.append((track, format)) }
        }

        let folder = ExportFolder.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let result = folder.appendingPathComponent(fileName(url, options: options))
        do {
            let job = try ExportJob(
                asset: asset, clip: clip, frame: frame, options: options, lut: cube, output: result,
                video: video, range: range, sound: sound,
                fileItems: fileItems, trackItems: videoItems, progress: progress)
            try await withTaskCancellationHandler {
                try await job.run()
            } onCancel: {
                job.cancel()
            }
            try Task.checkCancellation()
            return result
        } catch {
            ExportFolder.remove(result)
            throw error
        }
    }

    /// RawLog_2026-12-20_01-34-07_AppleLog2.mov -> RawLog_2026-12-20_01-34-07_Rec709_2.39x1.mov
    private static func fileName(_ url: URL, options: ExportOptions) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        if options.lens?.settings.isNeeded == true {
            // Název logu musí zůstat na konci, podle něj se pozná klip bez značky.
            name.insert(contentsOf: "_Objektiv", at: name.range(of: "_AppleLog")?.lowerBound ?? name.endIndex)
        }
        if options.look != .log {
            for tag in ["_AppleLog2", "_AppleLog"] where name.hasSuffix(tag) { name.removeLast(tag.count) }
            name += "_" + (options.look.filmLook?.fileTag ?? (options.look == .lut ? "LUT" : "Rec709"))
        }
        if let aspect = options.aspect {
            // Název logu musí zůstat na konci, podle něj se pozná klip bez značky.
            let crop = "_" + aspect.rawValue.replacingOccurrences(of: ":", with: "x")
            if options.look == .log, let place = name.range(of: "_AppleLog") {
                name.insert(contentsOf: crop, at: place.lowerBound)
            } else {
                name += crop
            }
        }
        return name + ".mov"
    }

    /// Log potřebuje víc dat, ve střihu se s ním bude ještě pracovat.
    static func bitRate(clip: ClipSource, frame: ExportFrame, options: ExportOptions) -> Int {
        let pixels = Double(frame.width * frame.height) * clip.fps
        // Z tabulek Applu: 220 Mb/s pro 1920 × 1080 a 29,97 snímku.
        if options.codec == .proRes { return Int(pixels * 3.54) }
        let log = options.look == .log
        // Dopočítané zrno je drobná kresba v každém snímku, na tu musí zbýt místo.
        let grain = options.lens.map { !$0.texture.baked && $0.texture.film != .off } ?? false
        return Int(min(max(pixels * (log ? 1.0 : grain ? 0.5 : 0.35), 12e6), log ? 400e6 : grain ? 160e6 : 120e6))
    }

    static func seconds(clip: ClipSource, options: ExportOptions) -> Double {
        guard let range = options.range else { return clip.duration }
        return max(min(range.upperBound, clip.duration) - range.lowerBound, 0)
    }

    static func estimatedBytes(clip: ClipSource, frame: ExportFrame, options: ExportOptions) -> Int64 {
        Int64(Double(bitRate(clip: clip, frame: frame, options: options)) * seconds(clip: clip, options: options) / 8)
    }

    private static func checkSpace(_ needed: Int64) throws {
        let values = try? FileManager.default.temporaryDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, free > 0 else { return }
        // Při dokončení se soubor jednou přeskládá, proto dvojnásobek.
        if free < needed * 2 + 200_000_000 { throw SimpleError("V telefonu není dost místa na export") }
    }
}

/// Exporty leží v dočasné složce, aby se nepletly mezi původní klipy.
enum ExportFolder {
    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Exporty") }

    /// Smaže jeden export i s jeho složkou.
    static func remove(_ export: URL) { try? FileManager.default.removeItem(at: export.deletingLastPathComponent()) }

    /// Uklidí zbytky, které po sobě nechala třeba zavřená aplikace.
    static func clean() { try? FileManager.default.removeItem(at: root) }
}

/// Jeden běžící export. Snímky čte i zapisuje jediné vlákno, zrušit jde odkudkoli.
private final class ExportJob: @unchecked Sendable {
    private struct Sound {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
        var done = false
    }

    private let clip: ClipSource
    private let frame: ExportFrame
    private let options: ExportOptions
    private let range: CMTimeRange
    private let progress: @Sendable (Double) -> Void
    private let renderer: GalleryRenderer
    /// Napodobený objektiv se počítá před barvami, v plném rozlišení klipu.
    private let lens: LensRenderer?
    private let labels: BurnInMaker?
    private var optic: CVPixelBuffer?
    private let reader: AVAssetReader
    private let source: AVAssetReaderTrackOutput
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var sound: [Sound] = []
    private var frames = 0
    /// Přečtený snímek, který přijde na řadu až po tomhle.
    private var waiting: CMSampleBuffer?
    private var reported = 0.0

    private let lock = NSLock()
    private var cancelled = false

    init(asset: AVAsset, clip: ClipSource, frame: ExportFrame, options: ExportOptions, lut: CubeLUT?, output: URL,
         video track: AVAssetTrack, range: CMTimeRange, sound tracks: [(track: AVAssetTrack, format: CMFormatDescription)],
         fileItems: [AVMetadataItem], trackItems: [AVMetadataItem],
         progress: @escaping @Sendable (Double) -> Void) throws {
        self.clip = clip
        self.frame = frame
        self.options = options
        self.range = range
        self.progress = progress
        let look = options.look
        let made = try GalleryRenderer(lut: look == .lut ? lut : nil)
        renderer = made
        lens = options.lens == nil ? nil : try LensRenderer()
        labels = options.burnIn.flatMap { BurnInMaker($0, width: frame.width, height: frame.height, device: made.device) }

        // AVAssetReader vrací pixely ze souboru bez převodu barev, na rozdíl od AVVideoComposition.
        reader = try AVAssetReader(asset: asset)
        source = try ClipSource.readerOutput(track, settings: clip.pixelSettings)
        source.alwaysCopiesSampleData = false
        guard reader.canAdd(source) else { throw SimpleError("Klip nejde přečíst") }
        reader.add(source)
        reader.timeRange = range

        writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true
        writer.metadata = fileItems

        let format = options.codec == .proRes ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
                                             : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferWidthKey as String: frame.width,
            kCVPixelBufferHeightKey as String: frame.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        // Vzorový buffer se značkami řekne zapisovači předem, jaké barvy přijdou.
        var sample: CVPixelBuffer?
        CVPixelBufferCreate(nil, frame.width, frame.height, format, attributes as CFDictionary, &sample)
        var hint: CMVideoFormatDescription?
        if let sample {
            Self.tag(sample, look: look, profile: clip.profile)
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: sample, formatDescriptionOut: &hint)
        }

        let rate = max(1, Int(clip.fps.rounded()))
        var settings: [String: Any] = [
            AVVideoCodecKey: options.codec == .proRes ? AVVideoCodecType.proRes422HQ : AVVideoCodecType.hevc,
            AVVideoWidthKey: frame.width,
            AVVideoHeightKey: frame.height,
        ]
        if options.codec == .hevc {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: VideoExporter.bitRate(clip: clip, frame: frame, options: options),
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoExpectedSourceFrameRateKey: rate,
                AVVideoMaxKeyFrameIntervalKey: rate,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any]
        }
        if look != .log {
            // Shoduje se se značkou na snímcích, takže se nic nepřepočítává.
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw SimpleError("Export v tomto rozlišení iPhone neumí")
        }
        let outputSettings = settings, formatHint = hint
        var videoInput: AVAssetWriterInput!
        try ObjCTry.run {
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings, sourceFormatHint: formatHint)
        }
        video = videoInput
        video.expectsMediaDataInRealTime = false
        video.metadata = trackItems
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: attributes)
        guard writer.canAdd(video) else { throw SimpleError("Nejde přidat obrazovou stopu") }
        writer.add(video)

        // Zvuk se jen přepíše, beze ztráty kvality. Vlastní čtečka, aby se obraz a zvuk navzájem neblokovaly.
        for item in tracks {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: item.format)
            input.expectsMediaDataInRealTime = false
            let soundReader = try AVAssetReader(asset: asset)
            let soundOutput = try ClipSource.readerOutput(item.track, settings: nil)
            guard writer.canAdd(input), soundReader.canAdd(soundOutput) else {
                throw SimpleError("Zvuk klipu nejde přenést")
            }
            writer.add(input)
            soundReader.add(soundOutput)
            soundReader.timeRange = range
            sound.append(Sound(reader: soundReader, output: soundOutput, input: input))
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func run() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { try self.work() })
            }
        }
    }

    private func work() throws {
        do {
            try copyEverything()
        } catch {
            reader.cancelReading()
            sound.forEach { $0.reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }

    private func copyEverything() throws {
        guard reader.startReading() else { throw reader.error ?? SimpleError("Klip nejde přečíst") }
        for item in sound {
            guard item.reader.startReading() else { throw item.reader.error ?? SimpleError("Zvuk nejde přečíst") }
        }
        guard writer.startWriting() else { throw writer.error ?? SimpleError("Zápis nejde spustit") }
        writer.startSession(atSourceTime: range.start)

        var videoDone = false
        var idle = 0
        while true {
            if isCancelled { throw CancellationError() }
            guard writer.status == .writing else { throw writer.error ?? SimpleError("Zápis selhal") }
            var moved = false
            if !videoDone, video.isReadyForMoreMediaData {
                videoDone = try autoreleasepool { try !copyFrame() }
                moved = true
            }
            for i in sound.indices {
                // Po dávkách, aby dlouhý zvuk nezdržel zrušení.
                for _ in 0..<32 where !sound[i].done && sound[i].input.isReadyForMoreMediaData {
                    try copySound(i)
                    moved = true
                }
            }
            if videoDone, sound.allSatisfy({ $0.done }) { break }
            idle = moved ? 0 : idle + 1
            if idle > 10_000 { throw SimpleError("Zápis se zastavil") }
            if !moved { usleep(2000) }
        }
        guard frames > 0 else { throw SimpleError("V klipu není žádný snímek") }

        writer.endSession(atSourceTime: range.end)
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        if isCancelled { throw CancellationError() }
        guard writer.status == .completed else { throw writer.error ?? SimpleError("Zápis selhal") }
        progress(1)
    }

    /// Vrací false, když už v klipu nic není.
    private func copyFrame() throws -> Bool {
        // Neostrost pohybem potřebuje vidět i následující snímek.
        let ahead = (options.lens?.settings.shutter ?? 0) > 0
        if ahead, waiting == nil, frames == 0 { waiting = source.copyNextSampleBuffer() }
        let fresh = source.copyNextSampleBuffer()
        if fresh == nil, reader.status != .completed { throw reader.error ?? SimpleError("Klip nejde dočíst") }
        guard let sample = ahead ? waiting : fresh else {
            video.markAsFinished()
            return false
        }
        waiting = ahead ? fresh : nil
        guard let image = CMSampleBufferGetImageBuffer(sample) else { return true }
        if frames == 0 { try ClipSource.checkColors(image) }
        guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? SimpleError("Chybí paměť pro snímky") }
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
        guard let buffer = created else { throw SimpleError("Málo paměti") }
        Self.tag(buffer, look: options.look, profile: clip.profile)
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        var picture = image
        if let lens, let recipe = options.lens {
            let made = try optic ?? LensRenderer.buffer(clip.width, clip.height, is420: clip.is420)
            optic = made
            let next = waiting.flatMap { late in
                CMSampleBufferGetImageBuffer(late).map {
                    LensNeighbor(image: $0, time: CMSampleBufferGetPresentationTimeStamp(late).seconds)
                }
            }
            try lens.render(image, clip: clip, recipe: recipe, time: time.seconds, quality: .full, next: next, into: made)
            picture = made
        }
        try renderer.export(picture, clip: clip, look: options.look, grade: options.grade, strength: options.strength,
                            crop: frame.crop, label: labels?.label(at: time.seconds), into: buffer)

        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw writer.error ?? SimpleError("Snímek nejde zapsat")
        }
        frames += 1
        let length = range.duration.seconds
        let share = length > 0 ? min(max((time - range.start).seconds / length, 0), 0.99) : 0
        if share - reported >= 0.005 {
            reported = share
            progress(share)
        }
        return true
    }

    private func copySound(_ i: Int) throws {
        guard let sample = sound[i].output.copyNextSampleBuffer() else {
            if sound[i].reader.status != .completed {
                throw sound[i].reader.error ?? SimpleError("Zvuk nejde dočíst")
            }
            sound[i].input.markAsFinished()
            sound[i].done = true
            return
        }
        guard CMSampleBufferGetNumSamples(sample) > 0 else { return }
        guard sound[i].input.append(sample) else { throw writer.error ?? SimpleError("Zvuk nejde zapsat") }
    }

    /// Log dostane zpátky značku originálu, hotový obraz Rec. 709.
    private static func tag(_ buffer: CVPixelBuffer, look: GalleryLook, profile: LogTarget) {
        if look == .log {
            LogTags.apply(profile, to: buffer)
            return
        }
        CVBufferRemoveAttachment(buffer, kCVImageBufferLogTransferFunctionKey)
        let tags: [(CFString, CFString)] = [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ]
        for (key, value) in tags { CVBufferSetAttachment(buffer, key, value, .shouldPropagate) }
    }
}
