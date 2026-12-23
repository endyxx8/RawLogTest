import Foundation
import QuartzCore

/// Napodobený objektiv v živém náhledu. Hloubka se počítá vedle a pomaleji, obraz na ni nečeká a použije poslední hotovou.
/// Když telefon nestíhá ani kreslení, zmenší se obraz, a kdyby nestačilo ani to, ukáže se chvíli bez objektivu.
/// Do záznamu nic z toho nejde. Při natáčení se vypne, aby výkon a teplota zůstaly pro záznam.
final class LiveLens: @unchecked Sendable {
    private struct Wish {
        var settings = LensSettings.off
        var film = FilmTexture.off
        var turns = 0
        var equivalent = 24.0
        var allowed = true
    }

    private let lock = NSLock()
    private var wish = Wish()
    private var busy = false
    private var failures = 0
    private let queue = DispatchQueue(label: "objektiv.nahled", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var renderer: LensRenderer?

    private let eyes = DispatchQueue(label: "objektiv.nahled.hloubka", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var scout: LensRenderer? // jen fronta `eyes`
    // Pod zámkem
    private var view: LensView?
    private var looking = false
    private var lastLook = 0.0
    private var size = 0
    private var drawTime = 0.0, lookTime = 0.0
    private var drawn = 0, skipped = 0, rests = 0
    private var restUntil = 0.0

    private static let sizes = [1152, 896, 704]
    /// Snímek náhledu musí být hotový dřív, než přijde další.
    private static let budget = 0.030

    /// Jak rychle to na tomhle telefonu běželo, do diagnostiky.
    var summary: String? {
        locked {
            guard drawn > 0 else { return nil }
            return String(format: "Objektiv v náhledu: kreslení %.0f ms, hloubka %.0f ms, velikost %d, ukázáno %d, vynecháno %d, odpočinky %d",
                          drawTime * 1000, lookTime * 1000, Self.sizes[size], drawn, skipped, rests)
        }
    }

    private func locked<T>(_ action: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return action()
    }

    func update(_ settings: CameraSettings) {
        locked {
            let next = settings.lens
            if next != wish.settings {
                failures = 0
                restUntil = 0
            }
            if !next.depth { view = nil }
            wish.settings = next
            wish.film = settings.film
            // Měřicí pomůcky musejí vidět obraz ze senzoru, ne napodobený.
            wish.allowed = !settings.falseColor && settings.monitor != .log
        }
        if !settings.lens.isOn { queue.async { self.renderer = nil } }
        if !settings.lens.depth { eyes.async { self.scout = nil } }
    }

    var turns: Int {
        get { locked { wish.turns } }
        set { locked { wish.turns = newValue } }
    }
    func setEquivalent(_ focal: Double) { if focal >= 10, focal <= 400 { locked { wish.equivalent = focal } } }

    /// Vrací false, když se má ukázat snímek tak, jak přišel. Jinak `done` dostane hotový, nebo se snímek vynechá.
    func take(_ frame: MonitorFrame, time: Double, done: @escaping (MonitorFrame) -> Void) -> Bool {
        let clock = CACurrentMediaTime()
        let (now, free, look) = locked { () -> (Wish, Bool, Bool) in
            let on = wish.settings.isOn && wish.allowed && failures < 3 && clock >= restUntil
            let heat = ProcessInfo.processInfo.thermalState
            guard on, heat != .serious, heat != .critical else { return (Wish(), false, false) }
            // Hloubka nejvýš desetkrát za vteřinu, na zahřátém telefonu čtyřikrát.
            let look = wish.settings.depth && !looking && clock - lastLook > max(heat == .nominal ? 0.1 : 0.25, lookTime)
            if look {
                looking = true
                lastLook = clock
            }
            guard !busy else {
                skipped += 1
                return (wish, false, look)
            }
            busy = true
            return (wish, true, look)
        }
        guard now.settings.isOn else { return false }
        if look { self.look(frame, time: time, wish: now) }
        guard free else { return true }
        queue.async {
            var result = frame
            let started = CACurrentMediaTime()
            let (view, size) = self.locked { (self.view, self.size) }
            do {
                let renderer = try self.renderer ?? LensRenderer()
                self.renderer = renderer
                let image = try renderer.renderLive(frame.texture, profile: frame.profile, turns: now.turns, settings: now.settings,
                                                    equivalent: now.equivalent, film: now.film, time: time,
                                                    view: now.settings.depth ? view : nil, long: Self.sizes[size])
                result = MonitorFrame(texture: image, profile: frame.profile, clip: frame.clip, histogram: frame.histogram)
                self.locked { self.failures = 0 }
            } catch {
                NSLog("RawLog objektiv v nahledu: %@", "\(error)")
                self.locked { self.failures += 1 }
            }
            done(result)
            self.measured(CACurrentMediaTime() - started)
        }
        return true
    }

    private func measured(_ seconds: Double) {
        locked {
            busy = false
            drawn += 1
            // První snímky připravují shadery a zrno, ty se nepočítají.
            guard drawn > 5 else { return }
            drawTime = drawTime == 0 ? seconds : drawTime * 0.9 + seconds * 0.1
            guard drawTime > Self.budget else { return }
            if size < Self.sizes.count - 1 {
                size += 1
                drawTime = Self.budget * 0.7
            } else if drawTime > 0.06 {
                rests += 1
                restUntil = CACurrentMediaTime() + 10
                drawTime = 0
            }
        }
    }

    private func look(_ frame: MonitorFrame, time: Double, wish: Wish) {
        eyes.async {
            let started = CACurrentMediaTime()
            var made: LensView?
            do {
                let scout = try self.scout ?? LensRenderer()
                self.scout = scout
                made = try scout.lookLive(frame.texture, profile: frame.profile, turns: wish.turns, settings: wish.settings,
                                          equivalent: wish.equivalent, time: time)
            } catch {
                NSLog("RawLog hloubka v nahledu: %@", "\(error)")
                self.locked { self.failures += 1 }
            }
            let spent = CACurrentMediaTime() - started
            self.locked {
                self.looking = false
                self.lookTime = self.lookTime == 0 ? min(spent, 0.2) : self.lookTime * 0.8 + spent * 0.2
                if let made, self.wish.settings.depth, self.wish.turns == wish.turns { self.view = made }
            }
        }
    }
}
