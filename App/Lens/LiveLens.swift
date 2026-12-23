import Foundation
import QuartzCore

/// Napodobený objektiv v živém náhledu. Počítá se jen přibližně a tak rychle, jak telefon stíhá,
/// do záznamu nic z toho nejde. Při natáčení se vypne, aby výkon a teplota zůstaly pro záznam.
final class LiveLens: @unchecked Sendable {
    private struct Wish {
        var settings = LensSettings.off
        var film = FilmTexture.off
        var turns = 0
        var equivalent = 24.0
        var recording = false
        var allowed = true
    }

    private let lock = NSLock()
    private var wish = Wish()
    private var busy = false
    private var failures = 0
    private let queue = DispatchQueue(label: "objektiv.nahled", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var renderer: LensRenderer?

    private func locked<T>(_ action: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return action()
    }

    func update(_ settings: CameraSettings) {
        locked {
            let next = settings.lens
            if next != wish.settings { failures = 0 }
            wish.settings = next
            wish.film = settings.film
            // Měřicí pomůcky musejí vidět obraz ze senzoru, ne napodobený.
            wish.allowed = !settings.falseColor && settings.monitor != .log
        }
        if !settings.lens.isOn { queue.async { self.renderer = nil } }
    }

    var turns: Int {
        get { locked { wish.turns } }
        set { locked { wish.turns = newValue } }
    }
    func setEquivalent(_ focal: Double) { if focal >= 10, focal <= 400 { locked { wish.equivalent = focal } } }
    func setRecording(_ on: Bool) { locked { wish.recording = on } }

    /// Vrací false, když se má ukázat snímek tak, jak přišel. Jinak `done` dostane hotový, nebo se snímek vynechá.
    func take(_ frame: MonitorFrame, time: Double, done: @escaping (MonitorFrame) -> Void) -> Bool {
        let (now, free) = locked { () -> (Wish, Bool) in
            let on = wish.settings.isOn && wish.allowed && !wish.recording && failures < 3
            guard on else { return (Wish(), false) }
            defer { busy = true }
            return (wish, !busy)
        }
        guard now.settings.isOn else { return false }
        guard free else { return true }
        queue.async {
            var result = frame
            do {
                let renderer = try self.renderer ?? LensRenderer()
                self.renderer = renderer
                let image = try renderer.renderLive(frame.texture, profile: frame.profile, turns: now.turns, settings: now.settings,
                                                    equivalent: now.equivalent, film: now.film, time: time)
                result = MonitorFrame(texture: image, profile: frame.profile, clip: frame.clip, histogram: frame.histogram)
                self.locked { self.failures = 0 }
            } catch {
                NSLog("RawLog objektiv v nahledu: %@", "\(error)")
                self.locked { self.failures += 1 }
            }
            done(result)
            self.locked { self.busy = false }
        }
        return true
    }
}
