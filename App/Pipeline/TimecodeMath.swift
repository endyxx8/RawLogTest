import Foundation

/// Počítání s časovým kódem. Vždycky bez vynechávání čísel (non-drop):
/// u 23,976 a 29,97 se počítá 24 a 30 čísel na vteřinu, jak to dělají kamery i střihové programy.
enum TimecodeMath {
    /// Počet snímků za celý den, po něm se počítá zase od nuly.
    static func framesPerDay(base: Int) -> Int { 24 * 60 * 60 * max(base, 1) }

    /// Číslo snímku podle denního času ve vteřinách od půlnoci.
    static func frame(secondsOfDay: Double, base: Int) -> Int {
        guard secondsOfDay.isFinite else { return 0 }
        // Malý přídavek brání tomu, aby 0,9999999 snímku spadlo o číslo níž.
        let frame = Int((max(secondsOfDay, 0) * Double(max(base, 1)) + 1e-6).rounded(.down))
        return wrapped(frame, base: base)
    }

    static func wrapped(_ frame: Int, base: Int) -> Int {
        let day = framesPerDay(base: base)
        let rest = frame % day
        return rest < 0 ? rest + day : rest
    }

    static func text(frame: Int, base: Int) -> String {
        let fps = max(base, 1), now = wrapped(frame, base: base)
        let seconds = now / fps
        return String(format: "%02d:%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60, now % fps)
    }

    /// Opak `text`, nil = text není platný časový kód.
    static func frame(text: String, base: Int) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 4, let h = parts[0], let m = parts[1], let s = parts[2], let f = parts[3],
              (0..<24).contains(h), (0..<60).contains(m), (0..<60).contains(s), (0..<max(base, 1)).contains(f) else {
            return nil
        }
        return ((h * 60 + m) * 60 + s) * max(base, 1) + f
    }

    /// Jeden vzorek stopy platí pro celou vteřinu. `second` je pořadí vteřiny v klipu.
    static func sample(second: Int, start: Int, base: Int) -> (index: Int, frame: Int) {
        let index = second * max(base, 1)
        return (index, wrapped(start + index, base: base))
    }

    /// Soubor .mov chce číslo snímku jako čtyři bajty od nejvyššího.
    static func bytes(frame: Int) -> [UInt8] {
        let value = UInt32(bitPattern: Int32(truncatingIfNeeded: frame))
        return [UInt8(value >> 24 & 255), UInt8(value >> 16 & 255), UInt8(value >> 8 & 255), UInt8(value & 255)]
    }

    static func frame(bytes: [UInt8]) -> Int? {
        guard bytes.count == 4 else { return nil }
        let value = bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return Int(Int32(bitPattern: value))
    }
}
