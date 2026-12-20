import AVFoundation
import AudioToolbox

/// Jeden způsob, jak po iOS chtít RAW snímky. Měření porovná všechny.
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
    var timestamps: [Double] = []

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
    private var stats = StreamStats()
    private var onPhoto: ((AVCapturePhoto) -> Void)?
    private var onDrained: ((StreamStats) -> Void)?

    override init() {
        super.init()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: queue)
    }

    func start(mode: CaptureMode, pixelFormat: OSType, onPhoto: ((AVCapturePhoto) -> Void)?) {
        queue.async {
            self.stats = StreamStats()
            self.maxInFlight = mode.maxInFlight
            self.pixelFormat = pixelFormat
            self.onPhoto = onPhoto
            self.running = true
        }
    }

    /// Přestane žádat o snímky a počká, až dorazí ty rozpracované (nejdéle 3 s).
    func stop(completion: @escaping (StreamStats) -> Void) {
        queue.async {
            self.running = false
            self.onDrained = completion
            self.finishIfDrained()
            self.queue.asyncAfter(deadline: .now() + 3) {
                guard self.onDrained != nil, !self.running else { return }
                if !self.pending.isEmpty {
                    self.stats.lastError = "\(self.pending.count) snímků se nedokončilo"
                    self.pending.removeAll()
                }
                self.finishIfDrained()
            }
        }
    }

    private func finishIfDrained() {
        guard !running, pending.isEmpty, let done = onDrained else { return }
        onDrained = nil
        onPhoto = nil
        done(stats)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard running else { return }
        stats.sensorFrames += 1
        guard pending.count < maxInFlight else {
            stats.skippedBusy += 1
            return
        }

        let settings = AVCapturePhotoSettings(rawPixelFormatType: pixelFormat)
        if #available(iOS 18.0, *), photoOutput.isShutterSoundSuppressionSupported {
            settings.isShutterSoundSuppressionEnabled = true
        }
        let id = settings.uniqueID
        let proxy = PhotoProxy(
            onPhoto: { [weak self] photo, error in self?.received(photo, error: error) },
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
        }
    }

    private func received(_ photo: AVCapturePhoto, error: Error?) {
        let now = clock.map { CMClockGetTime($0).seconds }
        queue.async {
            if let error {
                self.stats.errors += 1
                self.stats.lastError = error.localizedDescription
                return
            }
            guard photo.isRawPhoto, photo.pixelBuffer != nil else { return }
            let time = photo.timestamp.seconds
            self.stats.delivered += 1
            self.stats.timestamps.append(time)
            if let now { self.stats.latencySum += max(0, now - time) }
            self.onPhoto?(photo)
        }
    }

    private func finished(_ id: Int64, error: Error?) {
        queue.async {
            if let error { self.stats.lastError = error.localizedDescription }
            self.pending[id] = nil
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
