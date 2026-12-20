import AVFoundation
import VideoToolbox

enum ClipCodec: String, CaseIterable, Identifiable, Codable {
    case hevc = "HEVC 10bit"
    case proResLT = "ProRes 422 LT"
    case proRes = "ProRes 422"
    case proResHQ = "ProRes 422 HQ"

    var id: String { rawValue }
    var is420: Bool { self == .hevc }

    var pixelFormat: OSType {
        is420 ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
              : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
    }

    private var avCodec: AVVideoCodecType {
        switch self {
        case .hevc: return .hevc
        case .proResLT: return .proRes422LT
        case .proRes: return .proRes422
        case .proResHQ: return .proRes422HQ
        }
    }

    private var fourCC: CMVideoCodecType {
        switch self {
        case .hevc: return kCMVideoCodecType_HEVC
        case .proResLT: return kCMVideoCodecType_AppleProRes422LT
        case .proRes: return kCMVideoCodecType_AppleProRes422
        case .proResHQ: return kCMVideoCodecType_AppleProRes422HQ
        }
    }

    /// Ověří přímo u systému, jestli tenhle iPhone kodek umí.
    var isAvailable: Bool {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: 3840, height: 2160, codecType: fourCC, encoderSpecification: nil,
            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
            compressionSessionOut: &session)
        if let session { VTCompressionSessionInvalidate(session) }
        return status == noErr
    }

    static let hevcRates = [100, 200, 300, 400]

    /// Přibližný datový tok v Mb/s. ProRes podle tabulek Applu pro 3840x2160 a 30 fps.
    func megabits(width: Int, height: Int, rate: FrameRate, hevc: Int) -> Double {
        let load = Double(width * height) / Double(3840 * 2160) * rate.value / 30
        switch self {
        case .hevc: return Double(hevc)
        case .proResLT: return 410 * load
        case .proRes: return 589 * load
        case .proResHQ: return 884 * load
        }
    }

    func settings(width: Int, height: Int, rate: FrameRate, megabits: Int) -> [String: Any] {
        var result: [String: Any] = [
            AVVideoCodecKey: avCodec, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ]
        if self == .hevc {
            result[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: megabits * 1_000_000,
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoExpectedSourceFrameRateKey: rate.base,
                AVVideoMaxKeyFrameIntervalKey: rate.base,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any]
        }
        return result
    }
}

/// Značky, podle kterých střihový program pozná Apple Log.
enum LogTags {
    /// Log 2 umí systém označit až od iOS 26.
    static func canTag(_ target: LogTarget) -> Bool {
        if target == .appleLog { return true }
        if #available(iOS 26.0, *) { return true }
        return false
    }

    static func apply(_ target: LogTarget, to buffer: CVPixelBuffer) {
        func set(_ key: CFString, _ value: CFString) {
            CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
        }
        set(kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020)
        CVBufferRemoveAttachment(buffer, kCVImageBufferTransferFunctionKey)
        switch target {
        case .appleLog:
            set(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020)
            set(kCVImageBufferLogTransferFunctionKey, kCVImageBufferLogTransferFunction_AppleLog)
        case .appleLog2:
            // Apple v hlavičkách CoreVideo uvádí, že primární barvy mají zůstat nevyplněné.
            CVBufferRemoveAttachment(buffer, kCVImageBufferColorPrimariesKey)
            if #available(iOS 26.0, *) {
                set(kCVImageBufferLogTransferFunctionKey, kCVImageBufferLogTransferFunction_AppleLog2)
            }
        }
    }

    /// Přečte z hotového souboru, co v něm opravdu je.
    static func readBack(_ url: URL) async -> [String] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let format = try? await track.load(.formatDescriptions).first else {
            return ["Soubor nejde přečíst zpět"]
        }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        var lines = ["Rozměr v souboru: \(size.width)x\(size.height)"]
        if let fps = try? await track.load(.nominalFrameRate) {
            lines.append(String(format: "Snímková frekvence v souboru: %.3f", fps))
        }
        if let rate = try? await track.load(.estimatedDataRate) {
            lines.append(String(format: "Datový tok: %.0f Mb/s", rate / 1_000_000))
        }
        let all = CMFormatDescriptionGetExtensions(format) as? [String: Any] ?? [:]
        for (label, key) in [("Primární barvy", kCVImageBufferColorPrimariesKey),
                             ("Přenosová funkce", kCVImageBufferTransferFunctionKey),
                             ("Matice YCbCr", kCVImageBufferYCbCrMatrixKey),
                             ("Log křivka", kCVImageBufferLogTransferFunctionKey)] {
            lines.append("\(label): \(all[key as String].map { "\($0)" } ?? "neuvedeno")")
        }
        return lines
    }
}

/// Zapisuje klip. Volá se jen z jedné fronty.
final class ClipRecorder {
    let url: URL
    private(set) var written = 0
    private(set) var filled = 0   // zopakované snímky místo chybějících
    private(set) var rejected = 0 // enkodér nestíhal
    private(set) var audioBuffers = 0

    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let target: LogTarget
    private let frameDuration: CMTime
    private var start: CMTime?
    private var lastIndex = -1
    private var lastBuffer: CVPixelBuffer?
    private var waitingAudio: [CMSampleBuffer] = []

    init(url: URL, codec: ClipCodec, target: LogTarget, width: Int, height: Int, rate: FrameRate,
         megabits: Int, rotation: CGFloat, audioSettings: [String: Any]?) throws {
        self.url = url
        self.target = target
        frameDuration = rate.duration
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Když aplikace spadne nebo dojde baterie, zůstane klip čitelný až na posledních pár sekund.
        writer.movieFragmentInterval = CMTime(value: 5, timescale: 1)

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: codec.pixelFormat,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        // Vzorový buffer se značkami řekne zapisovači předem, jaké barvy přijdou.
        var sample: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, codec.pixelFormat, attributes as CFDictionary, &sample)
        var hint: CMVideoFormatDescription?
        if let sample {
            LogTags.apply(target, to: sample)
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: nil, imageBuffer: sample, formatDescriptionOut: &hint)
        }

        let settings = codec.settings(width: width, height: height, rate: rate, megabits: megabits)
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw SimpleError("\(codec.rawValue) v tomto rozlišení iPhone neumí")
        }
        var videoInput: AVAssetWriterInput!
        try ObjCTry.run {
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings, sourceFormatHint: hint)
        }
        video = videoInput
        video.expectsMediaDataInRealTime = true
        video.transform = CGAffineTransform(rotationAngle: rotation)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: video, sourcePixelBufferAttributes: attributes)
        guard writer.canAdd(video) else { throw SimpleError("Nejde přidat obrazovou stopu") }
        writer.add(video)

        var audioInput: AVAssetWriterInput?
        if let audioSettings, writer.canApply(outputSettings: audioSettings, forMediaType: .audio) {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }
        audio = audioInput
        guard writer.startWriting() else { throw writer.error ?? SimpleError("Zápis nejde spustit") }
    }

    func makeBuffer() -> CVPixelBuffer? {
        guard let pool = adaptor.pixelBufferPool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        if let buffer { LogTags.apply(target, to: buffer) }
        return buffer
    }

    /// `index` je pořadí snímku v přesném rastru fps. Díry se vyplní posledním snímkem, pokud enkodér stíhá.
    func append(_ buffer: CVPixelBuffer, index: Int, start startTime: CMTime) {
        guard index > lastIndex else { return }
        if start == nil {
            start = startTime
            writer.startSession(atSourceTime: startTime)
            let queued = waitingAudio
            waitingAudio = []
            queued.forEach { appendAudio($0) }
        }
        if let lastBuffer {
            // Opakuje se jen do volného enkodéru, skutečné snímky mají přednost.
            while lastIndex + 1 < index, video.isReadyForMoreMediaData {
                guard push(lastBuffer, index: lastIndex + 1) else { break }
                filled += 1
            }
        }
        if push(buffer, index: index) {
            written += 1
            lastBuffer = buffer
        }
    }

    private func push(_ buffer: CVPixelBuffer, index: Int) -> Bool {
        guard let start, writer.status == .writing else { return false }
        var waited = 0
        while !video.isReadyForMoreMediaData && waited < 20 {
            usleep(2000)
            waited += 1
        }
        let time = start + CMTimeMultiply(frameDuration, multiplier: Int32(index))
        guard video.isReadyForMoreMediaData, adaptor.append(buffer, withPresentationTime: time) else {
            rejected += 1
            return false
        }
        lastIndex = index
        return true
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        guard let audio, writer.status == .writing else { return }
        guard let start else {
            waitingAudio.append(sample)
            if waitingAudio.count > 300 { waitingAudio.removeFirst() }
            return
        }
        guard CMSampleBufferGetPresentationTimeStamp(sample) >= start, audio.isReadyForMoreMediaData else { return }
        if audio.append(sample) { audioBuffers += 1 }
    }

    func finish(completion: @escaping (Error?) -> Void) {
        guard let start, lastIndex >= 0, writer.status == .writing else {
            let error = writer.error ?? SimpleError("Nezapsal se žádný snímek")
            writer.cancelWriting()
            completion(error)
            return
        }
        writer.endSession(atSourceTime: start + CMTimeMultiply(frameDuration, multiplier: Int32(lastIndex + 1)))
        video.markAsFinished()
        audio?.markAsFinished()
        writer.finishWriting { [writer] in
            completion(writer.status == .completed ? nil : writer.error ?? SimpleError("Zápis selhal"))
        }
    }
}
