import AVFoundation
import VideoToolbox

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
        try checkSpace(estimatedBytes(clip: clip, frame: frame, look: options.look))
        var cube = lut
        if options.look == .lut, cube == nil { cube = try await GalleryLUT.load() }

        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw SimpleError("V souboru není obraz")
        }
        let range = try await video.load(.timeRange)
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
                asset: asset, clip: clip, frame: frame, look: options.look, strength: options.strength, lut: cube, output: result,
                video: video, end: range.end, sound: sound,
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
    static func bitRate(clip: ClipSource, frame: ExportFrame, look: GalleryLook) -> Int {
        let pixels = Double(frame.width * frame.height) * clip.fps
        let perPixel = look == .log ? 1.0 : 0.35
        let highest = look == .log ? 400e6 : 120e6
        return Int(min(max(pixels * perPixel, 12e6), highest))
    }

    static func estimatedBytes(clip: ClipSource, frame: ExportFrame, look: GalleryLook) -> Int64 {
        Int64(Double(bitRate(clip: clip, frame: frame, look: look)) * clip.duration / 8)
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
    private let look: GalleryLook
    private let strength: Double
    private let end: CMTime
    private let progress: @Sendable (Double) -> Void
    private let renderer: GalleryRenderer
    private let reader: AVAssetReader
    private let source: AVAssetReaderTrackOutput
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var sound: [Sound] = []
    private var frames = 0
    private var reported = 0.0

    private let lock = NSLock()
    private var cancelled = false

    init(asset: AVAsset, clip: ClipSource, frame: ExportFrame, look: GalleryLook, strength: Double, lut: CubeLUT?,
         output: URL,
         video track: AVAssetTrack, end: CMTime, sound tracks: [(track: AVAssetTrack, format: CMFormatDescription)],
         fileItems: [AVMetadataItem], trackItems: [AVMetadataItem],
         progress: @escaping @Sendable (Double) -> Void) throws {
        self.clip = clip
        self.frame = frame
        self.look = look
        self.strength = strength
        self.end = end
        self.progress = progress
        renderer = try GalleryRenderer(lut: look == .lut ? lut : nil)

        // AVAssetReader vrací pixely ze souboru bez převodu barev, na rozdíl od AVVideoComposition.
        reader = try AVAssetReader(asset: asset)
        source = try ClipSource.readerOutput(track, settings: clip.pixelSettings)
        source.alwaysCopiesSampleData = false
        guard reader.canAdd(source) else { throw SimpleError("Klip nejde přečíst") }
        reader.add(source)

        writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true
        writer.metadata = fileItems

        let format = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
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
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: frame.width,
            AVVideoHeightKey: frame.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: VideoExporter.bitRate(clip: clip, frame: frame, look: look),
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoExpectedSourceFrameRateKey: rate,
                AVVideoMaxKeyFrameIntervalKey: rate,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
        ]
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
        writer.startSession(atSourceTime: .zero)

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

        writer.endSession(atSourceTime: end)
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        if isCancelled { throw CancellationError() }
        guard writer.status == .completed else { throw writer.error ?? SimpleError("Zápis selhal") }
        progress(1)
    }

    /// Vrací false, když už v klipu nic není.
    private func copyFrame() throws -> Bool {
        guard let sample = source.copyNextSampleBuffer() else {
            if reader.status != .completed { throw reader.error ?? SimpleError("Klip nejde dočíst") }
            video.markAsFinished()
            return false
        }
        guard let image = CMSampleBufferGetImageBuffer(sample) else { return true }
        if frames == 0 { try ClipSource.checkColors(image) }
        guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? SimpleError("Chybí paměť pro snímky") }
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
        guard let buffer = created else { throw SimpleError("Málo paměti") }
        Self.tag(buffer, look: look, profile: clip.profile)
        try renderer.export(image, clip: clip, look: look, strength: strength, crop: frame.crop, into: buffer)

        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw writer.error ?? SimpleError("Snímek nejde zapsat")
        }
        frames += 1
        let share = end.seconds > 0 ? min(max(time.seconds / end.seconds, 0), 0.99) : 0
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
