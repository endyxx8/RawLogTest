import AVFoundation

/// Stopa s časovým kódem v souboru .mov: denní čas prvního snímku, bez vynechávání čísel.
/// Vzorek se přidá na začátku každé vteřiny, takže ji má i klip zachráněný po pádu.
/// Volá se jen z fronty zápisu, stejně jako ClipRecorder.
final class TimecodeTrack {
    let input: AVAssetWriterInput
    private let format: CMFormatDescription
    private let base: Int
    private let frameDuration: CMTime
    /// Číslo prvního snímku klipu.
    private var start: Int?
    /// Pořadí vteřiny, pro kterou přijde další vzorek.
    private var second = 0
    private(set) var failed = false

    /// nil = stopa nejde vytvořit, záznam pak běží bez ní.
    static func make(rate: FrameRate) -> TimecodeTrack? {
        var made: CMFormatDescription?
        let status = CMTimeCodeFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, timeCodeFormatType: CMTimeCodeFormatType(kCMTimeCodeFormatType_TimeCode32),
            frameDuration: rate.duration, frameQuanta: UInt32(rate.base), flags: UInt32(kCMTimeCodeFlag_24HourMax),
            extensions: nil, formatDescriptionOut: &made)
        guard status == noErr, let format = made else { return nil }
        var created: AVAssetWriterInput?
        do {
            try ObjCTry.run {
                created = AVAssetWriterInput(mediaType: .timecode, outputSettings: nil, sourceFormatHint: format)
            }
        } catch {
            return nil
        }
        guard let input = created else { return nil }
        input.expectsMediaDataInRealTime = true
        return TimecodeTrack(input: input, format: format, rate: rate)
    }

    private init(input: AVAssetWriterInput, format: CMFormatDescription, rate: FrameRate) {
        self.input = input
        self.format = format
        base = rate.base
        frameDuration = rate.duration
    }

    /// Denní čas prvního snímku.
    func begin(at date: Date) {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let hours = Double(parts.hour ?? 0), minutes = Double(parts.minute ?? 0)
        let seconds = Double(parts.second ?? 0) + Double(parts.nanosecond ?? 0) / 1e9
        start = TimecodeMath.frame(secondsOfDay: hours * 3600 + minutes * 60 + seconds, base: base)
    }

    var startText: String? { start.map { TimecodeMath.text(frame: $0, base: base) } }

    /// `index` je poslední zapsaný snímek. Doplní vzorky všech vteřin, které už začaly.
    /// Nečeká: když vstup zrovna nebere, vzorek přijde s dalším snímkem.
    func catchUp(index: Int, sessionStart: CMTime) {
        guard let start, !failed else { return }
        while second * base <= index, input.isReadyForMoreMediaData {
            let next = TimecodeMath.sample(second: second, start: start, base: base)
            let time = sessionStart + CMTimeMultiply(frameDuration, multiplier: Int32(next.index))
            guard let sample = makeSample(frame: next.frame, at: time) else {
                failed = true
                return
            }
            var appended = false
            do { try ObjCTry.run { appended = self.input.append(sample) } } catch { appended = false }
            guard appended else {
                failed = true
                return
            }
            second += 1
        }
    }

    private func makeSample(frame: Int, at time: CMTime) -> CMSampleBuffer? {
        var bytes = TimecodeMath.bytes(frame: frame)
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: 4, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: 4, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block) == kCMBlockBufferNoErr, let block,
            CMBlockBufferReplaceDataBytes(with: &bytes, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: 4) == kCMBlockBufferNoErr else { return nil }
        // Vzorek platí celou vteřinu. Co přesahuje konec klipu, odstřihne zapisovač při ukončení.
        var timing = CMSampleTimingInfo(duration: CMTimeMultiply(frameDuration, multiplier: Int32(base)),
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var size = 4
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    // MARK: Čtení ze souboru

    /// Začátek klipu podle časového kódu v souboru, nil = soubor stopu nemá.
    static func read(_ url: URL) async -> String? {
        await inspect(url)?.start
    }

    /// Řádky do diagnostiky.
    static func report(_ url: URL) async -> [String] {
        guard let found = await inspect(url) else { return ["Časový kód v souboru: chybí"] }
        return ["Časový kód v souboru: \(found.start), \(found.quanta) čísel za vteřinu, vzorků \(found.samples)",
                "Časový kód navázaný na obraz: \(found.linked ? "ano" : "ne")"]
    }

    private static func inspect(_ url: URL) async -> (start: String, quanta: Int, samples: Int, linked: Bool)? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .timecode).first,
              let format = try? await track.load(.formatDescriptions).first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let quanta = Int(CMTimeCodeFormatDescriptionGetFrameQuanta(format))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        var first: Int?
        var samples = 0
        while samples < 100_000, let sample = output.copyNextSampleBuffer() {
            samples += CMSampleBufferGetNumSamples(sample)
            if first == nil, let data = CMSampleBufferGetDataBuffer(sample) {
                var bytes = [UInt8](repeating: 0, count: 4)
                if CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: 4, destination: &bytes) == kCMBlockBufferNoErr {
                    first = TimecodeMath.frame(bytes: bytes)
                }
            }
        }
        reader.cancelReading()
        guard let first else { return nil }
        var linked = false
        if let video = try? await asset.loadTracks(withMediaType: .video).first,
           let tracks = try? await video.loadAssociatedTracks(ofType: .timecode) {
            linked = tracks.contains { $0.trackID == track.trackID }
        }
        return (TimecodeMath.text(frame: first, base: quanta), quanta, samples, linked)
    }
}
