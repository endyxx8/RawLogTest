import CoreMotion
import Foundation
import QuartzCore

/// Jediný správce pohybových čidel v aplikaci. Apple radí mít jen jeden, víc by si bralo data navzájem.
enum Motion {
    static let manager = CMMotionManager()
}

/// Zapisuje gyroskop a zrychlení ke klipu do souboru .gcsv. Všechno běží na vlastní frontě,
/// zápis klipu ani vyvolání snímků na něj nečeká.
///
/// Čas: CoreMotion i hodiny AVFoundation (host time) počítají od spuštění telefonu a stojí ve spánku,
/// jde o tytéž hodiny jako `CACurrentMediaTime`. Začátek klipu se proto jen odečte.
final class GyroRecorder {
    private static let rate = 200.0
    /// Kolik vzorků zůstává v paměti, když se zrovna nenatáčí. Část z nich jde před první snímek.
    private static let kept = 1.0

    private let queue = DispatchQueue(label: "gyro.log", qos: .utility)
    private let callbacks = OperationQueue()

    // Jen fronta `queue`
    private var running = false
    private var gyro: [(time: Double, value: SIMD3<Double>)] = []
    private var accel: [(time: Double, value: SIMD3<Double>)] = []
    private var file: FileHandle?
    private var url: URL?
    private var start = 0.0
    private var end: Double?
    private var lastFlush = 0.0
    private var finishing: (() -> Void)?
    private var written = 0
    #if targetEnvironment(simulator)
    private var demo: DispatchSourceTimer?
    #endif

    init() {
        callbacks.maxConcurrentOperationCount = 1
        callbacks.underlyingQueue = queue
    }

    /// Zapnutá čidla běží pořád, aby byly vzorky i z chvíle před prvním snímkem.
    func setEnabled(_ on: Bool) {
        queue.async { on ? self.startSensors() : self.stopSensors() }
    }

    /// Založí soubor. `firstFrame` je začátek prvního snímku klipu v sekundách hodin telefonu.
    func begin(clip: URL, firstFrame: Double, header: GyroHeader) {
        queue.async {
            self.close()
            let target = GyroLog.file(for: clip)
            let text = GyroLog.header(header)
            guard FileManager.default.createFile(atPath: target.path, contents: Data(text.utf8)),
                  let handle = try? FileHandle(forWritingTo: target) else { return }
            _ = handle.seekToEndOfFile()
            self.file = handle
            self.url = target
            self.start = firstFrame
            self.end = nil
            self.written = 0
            self.lastFlush = 0
            if !self.running { self.startSensors() }
        }
    }

    /// Dopíše vzorky až kousek za poslední snímek a soubor zavře. `done` dostane počet zapsaných řádků.
    func end(lastFrame: Double, done: @escaping (Int) -> Void) {
        queue.async {
            guard self.file != nil, let current = self.url else { return done(0) }
            self.end = lastFrame
            self.queue.asyncAfter(deadline: .now() + GyroLog.after + 0.2) {
                // Mezitím mohl začít další klip, ten se zavírat nesmí.
                guard self.url == current else { return done(0) }
                self.flush(all: true)
                let count = self.written
                self.close()
                done(count)
            }
        }
    }

    /// Klip se nepovedl: soubor zavře a smaže.
    func cancel() {
        queue.async {
            let made = self.url
            self.close()
            if let made { try? FileManager.default.removeItem(at: made) }
        }
    }

    // MARK: Čidla (fronta queue)

    private func startSensors() {
        guard !running else { return }
        running = true
        let manager = Motion.manager
        #if targetEnvironment(simulator)
        if !manager.isGyroAvailable { return startDemo() }
        #endif
        if manager.isGyroAvailable {
            manager.gyroUpdateInterval = 1 / Self.rate
            manager.startGyroUpdates(to: callbacks) { [weak self] data, _ in
                guard let self, let data else { return }
                let r = data.rotationRate
                self.addGyro(data.timestamp, SIMD3<Double>(r.x, r.y, r.z))
            }
        }
        if manager.isAccelerometerAvailable {
            manager.accelerometerUpdateInterval = 1 / Self.rate
            manager.startAccelerometerUpdates(to: callbacks) { [weak self] data, _ in
                guard let self, let data else { return }
                let a = data.acceleration
                self.addAccel(data.timestamp, SIMD3<Double>(a.x, a.y, a.z))
            }
        }
    }

    private func stopSensors() {
        guard running else { return }
        running = false
        // Rozepsaný klip čidla potřebuje, vypnou se až po něm.
        guard file == nil else { return }
        Motion.manager.stopGyroUpdates()
        Motion.manager.stopAccelerometerUpdates()
        #if targetEnvironment(simulator)
        demo?.cancel()
        demo = nil
        #endif
        gyro = []
        accel = []
    }

    private func addGyro(_ time: Double, _ value: SIMD3<Double>) {
        gyro.append((time: time, value: value))
        if file == nil {
            trim(&gyro, before: time - Self.kept)
        } else if time - lastFlush > 0.5 {
            flush(all: false)
        }
    }

    private func addAccel(_ time: Double, _ value: SIMD3<Double>) {
        accel.append((time: time, value: value))
        if file == nil { trim(&accel, before: time - Self.kept) }
    }

    private func trim(_ samples: inout [(time: Double, value: SIMD3<Double>)], before limit: Double) {
        // Maže se po větších kusech, ne s každým vzorkem.
        guard samples.count > 64, let first = samples.first, first.time < limit - 0.25 else { return }
        samples.removeAll { $0.time < limit }
    }

    /// Zapíše, co už se dá. Zrychlení se dopočítává mezi dvěma vzorky, proto se čeká, až přijde i to pozdější.
    private func flush(all: Bool) {
        guard let file, let newest = gyro.last?.time else { return }
        lastFlush = newest
        var cut = newest
        if !all, let lastAccel = accel.last?.time { cut = min(cut, lastAccel) }
        let ready = gyro.filter { $0.time <= cut }
        gyro.removeAll { $0.time <= cut }
        let rows = GyroLog.merge(gyro: ready, accel: accel, start: start)
        var text = ""
        text.reserveCapacity(rows.count * 48)
        for (sample, raw) in zip(rows, ready) where GyroLog.keeps(raw.time, start: start, end: end) {
            text += GyroLog.row(sample)
            written += 1
        }
        trim(&accel, before: cut - 0.2)
        if !text.isEmpty { file.write(Data(text.utf8)) }
    }

    private func close() {
        file?.closeFile()
        file = nil
        url = nil
        end = nil
        if !running {
            running = true // stopSensors je jinak vynechá
            stopSensors()
        }
    }

    #if targetEnvironment(simulator)
    /// Simulátor čidla nemá. Pomalé houpání a tíha jako u telefonu drženého naležato.
    private func startDemo() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1 / Self.rate, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let t = CACurrentMediaTime()
            self.addAccel(t, SIMD3<Double>(-1, 0.02 * sin(t * 3), 0.03 * cos(t * 2)))
            self.addGyro(t, SIMD3<Double>(0.20 * sin(t * 2.1), 0.15 * sin(t * 1.3 + 1), 0.05 * cos(t * 3.7)))
        }
        timer.resume()
        demo = timer
    }
    #endif
}
