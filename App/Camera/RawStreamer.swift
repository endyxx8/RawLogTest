import AVFoundation
import AudioToolbox

/// Jeden způsob, jak po iOS chtít RAW snímky. Kalibrace vybere nejrychlejší.
struct CaptureMode: Identifiable, Equatable {
    let name: String
    let zeroShutterLag: Bool
    let responsive: Bool
    let maxInFlight: Int
    var id: String { name }

    static let all = [
        CaptureMode(name: "Základní", zeroShutterLag: false, responsive: false, maxInFlight: 3),
        CaptureMode(name: "Zero shutter lag", zeroShutterLag: true, responsive: false, maxInFlight: 4),
        CaptureMode(name: "ZSL + responsive", zeroShutterLag: true, responsive: true, maxInFlight: 6),
    ]
}

/// Počítadla jednoho běhu.
struct StreamStats {
    var sensorFrames = 0     // kolik snímků senzor opravdu dodal
    var requested = 0        // kolik RAW jsme chtěli
    var skippedBusy = 0      // kolikrát čekalo moc nedokončených RAW
    var delivered = 0        // kolik RAW přišlo
    var errors = 0
    var lastError: String?
    var latencySum = 0.0
    var timestamps: [Double] = [] // jen posledních pár set

    /// Při ZSL může iOS vrátit tentýž snímek dvakrát. Počítají se jen různé.
    var uniqueTimestamps: [Double] {
        var result: [Double] = []
        for t in timestamps.sorted() where result.isEmpty || t - result[result.count - 1] > 0.004 {
            result.append(t)
        }
        return result
    }

    var duplicates: Int { timestamps.count - uniqueTimestamps.count }

    var uniqueFPS: Double {
        let t = uniqueTimestamps
        guard t.count > 1, let a = t.first, let b = t.last, b > a else { return 0 }
        return Double(t.count - 1) / (b - a)
    }

    var longestGapMs: Double {
        let t = uniqueTimestamps
        return zip(t.dropFirst(), t).map { ($0 - $1) * 1000 }.max() ?? 0
    }

    var averageLatencyMs: Double { delivered > 0 ? latencySum / Double(delivered) * 1000 : 0 }

    var lines: [String] {
        var result = [
            "  senzor \(sensorFrames), vyžádáno \(requested), přišlo \(delivered), duplicitních \(duplicates)",
            String(format: "  přeskočeno pro vytížení %d, nejdelší mezera %.0f ms, zpoždění %.0f ms",
                   skippedBusy, longestGapMs, averageLatencyMs),
        ]
        if let lastError { result.append("  chyby: \(errors), poslední: \(lastError)") }
        return result
    }
}

/// Za každý snímek náhledu si řekne o jeden RAW snímek.
/// Všechen stav se mění jen na `queue`.
final class RawStreamer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let photoOutput = AVCapturePhotoOutput()
    let videoOutput = AVCaptureVideoDataOutput()
    let queue = DispatchQueue(label: "raw.streamer", qos: .userInteractive)
    var clock: CMClock?

    private var running = false
    private var maxInFlight = 3
    private var pixelFormat: OSType = 0
    private var pending: [Int64: PhotoProxy] = [:]
    /// Snímky, které už přišly, jen je iOS ještě neuzavřel. Další kvůli nim čekat nemusí.
    private var arrived: Set<Int64> = []
    private var stats = StreamStats()
    private var onFrame: ((RawFrame) -> Void)?
    private var onFailure: ((String) -> Void)?
    private var waiters: [(StreamStats) -> Void] = []

    override init() {
        super.init()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: queue)
    }

    func start(mode: CaptureMode, pixelFormat: OSType, onFrame: ((RawFrame) -> Void)?,
               onFailure: ((String) -> Void)? = nil) {
        queue.async {
            self.stats = StreamStats()
            self.maxInFlight = mode.maxInFlight
            self.pixelFormat = pixelFormat
            self.onFrame = onFrame
            self.onFailure = onFailure
            self.running = true
        }
    }

    /// Přestane žádat o snímky a počká, až dorazí ty rozpracované (nejdéle 2 s).
    func stop(completion: @escaping (StreamStats) -> Void) {
        queue.async {
            self.running = false
            self.waiters.append(completion)
            self.finishIfDrained()
            guard !self.waiters.isEmpty else { return }
            let stuck = Set(self.pending.keys)
            self.queue.asyncAfter(deadline: .now() + 2) {
                guard !self.running else { return }
                let lost = self.pending.keys.filter { stuck.contains($0) }
                guard !lost.isEmpty else { return }
                self.stats.lastError = "\(lost.count) snímků se nedokončilo"
                lost.forEach {
                    self.pending[$0] = nil
                    self.arrived.remove($0)
                }
                self.finishIfDrained()
            }
        }
    }

    func readStats(_ completion: @escaping (StreamStats) -> Void) {
        queue.async { completion(self.stats) }
    }

    private func finishIfDrained() {
        guard !running, pending.isEmpty, !waiters.isEmpty else { return }
        let done = waiters
        waiters = []
        onFrame = nil
        done.forEach { $0(stats) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard running else { return }
        stats.sensorFrames += 1
        guard pending.count - arrived.count < maxInFlight, pending.count < maxInFlight + 2 else {
            stats.skippedBusy += 1
            return
        }

        let settings = AVCapturePhotoSettings(rawPixelFormatType: pixelFormat)
        if #available(iOS 18.0, *), photoOutput.isShutterSoundSuppressionSupported {
            settings.isShutterSoundSuppressionEnabled = true
        }
        let id = settings.uniqueID
        let proxy = PhotoProxy(
            onPhoto: { [weak self] photo, error in self?.received(id, photo, error: error) },
            onFinish: { [weak self] error in self?.finished(id, error: error) })
        pending[id] = proxy
        do {
            try ObjCTry.run { self.photoOutput.capturePhoto(with: settings, delegate: proxy) }
            stats.requested += 1
        } catch {
            pending[id] = nil
            stats.errors += 1
            stats.lastError = error.localizedDescription
            running = false // stejné nastavení by selhalo pokaždé
            onFailure?(error.localizedDescription)
            finishIfDrained()
        }
    }

    private func received(_ id: Int64, _ photo: AVCapturePhoto, error: Error?) {
        let now = clock.map { CMClockGetTime($0).seconds }
        queue.async {
            if self.pending[id] != nil { self.arrived.insert(id) }
            if let error {
                self.stats.errors += 1
                self.stats.lastError = error.localizedDescription
                return
            }
            guard photo.isRawPhoto, let pixels = photo.pixelBuffer else { return }
            let time = photo.timestamp.seconds
            self.stats.delivered += 1
            self.stats.timestamps.append(time)
            if self.stats.timestamps.count > 900 { self.stats.timestamps.removeFirst(300) }
            if let now { self.stats.latencySum += max(0, now - time) }
            self.onFrame?(RawFrame(pixels: pixels, time: photo.timestamp, metadata: photo.metadata))
        }
    }

    private func finished(_ id: Int64, error: Error?) {
        queue.async {
            if let error { self.stats.lastError = error.localizedDescription }
            self.pending[id] = nil
            self.arrived.remove(id)
            self.finishIfDrained()
        }
    }
}

/// iOS drží delegáta jen slabě, proto má každý snímek vlastní objekt v `pending`.
private final class PhotoProxy: NSObject, AVCapturePhotoCaptureDelegate {
    private let onPhoto: (AVCapturePhoto, Error?) -> Void
    private let onFinish: (Error?) -> Void

    init(onPhoto: @escaping (AVCapturePhoto, Error?) -> Void, onFinish: @escaping (Error?) -> Void) {
        self.onPhoto = onPhoto
        self.onFinish = onFinish
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        // Starší iOS neumí zvuk závěrky vypnout nastavením.
        if #unavailable(iOS 18.0) { AudioServicesDisposeSystemSoundID(1108) }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        onPhoto(photo, error)
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        onFinish(error)
    }
}
