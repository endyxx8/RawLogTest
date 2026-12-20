import Foundation
import QuartzCore

/// Dvě uložená místa, mezi kterými se přeostřuje.
enum FocusMark: String, CaseIterable, Identifiable {
    case a = "A"
    case b = "B"

    var id: String { rawValue }
}

/// Hodiny jednoho plynulého přeostření. Celé běží na frontě kamery.
final class FocusPull {
    static let durations: [Double] = [0.5, 1, 2, 4, 8]

    private let timer: DispatchSourceTimer

    /// `step` dostává ujetý díl cesty 0 až 1. Počítá se z času, ne z počtu kroků: když telefon
    /// nestíhá, časovač zmeškané kroky sloučí do jednoho a přejezd přesto skončí včas.
    init(duration: Double, queue: DispatchQueue, step: @escaping (Double) -> Void) {
        let start = CACurrentMediaTime()
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30, leeway: .milliseconds(2))
        timer.setEventHandler {
            let part = min(max((CACurrentMediaTime() - start) / duration, 0), 1)
            step(FocusPull.ease(part))
        }
        timer.resume()
    }

    func stop() { timer.cancel() }

    /// Pozvolný rozjezd i dojezd. Krajní hodnoty vyjdou přesně 0 a 1.
    private static func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) }
}
