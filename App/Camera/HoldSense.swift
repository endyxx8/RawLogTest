import Foundation

/// Jak se telefon při natáčení držel. Displej se často otočí pozdě, nebo má uživatel otáčení zamčené, a klip by pak ležel
/// na boku. Rozhoduje proto tíha po většinu záběru.
struct HoldVote {
    /// Kolikrát se drželo v jednotlivých čtvrtotáčkách.
    private(set) var votes = [0, 0, 0, 0]

    /// Míří skoro kolmo dolů nebo nahoru, směr nejde poznat.
    static func isFlat(_ gravity: SIMD3<Double>) -> Bool { abs(gravity.z) > 0.8 }

    /// Čtvrtotáčky obrazu: 0 a 2 naležato, 1 na výšku, 3 vzhůru nohama. Mezi dvěma polohami nil.
    static func turns(_ gravity: SIMD3<Double>) -> Int? {
        guard !isFlat(gravity) else { return nil }
        let across = abs(gravity.x), down = abs(gravity.y)
        guard max(across, down) > 1.3 * min(across, down) else { return nil }
        if across > down { return gravity.x < 0 ? 0 : 2 }
        return gravity.y < 0 ? 1 : 3
    }

    mutating func add(_ gravity: SIMD3<Double>) {
        if let turns = Self.turns(gravity) { votes[turns] += 1 }
    }

    /// Poloha po většinu záběru, nil = nejasná a platí ta z displeje.
    var winner: Int? {
        let all = votes.reduce(0, +)
        guard all >= 4, let best = votes.indices.max(by: { votes[$0] < votes[$1] }), votes[best] * 3 >= all * 2 else { return nil }
        return best
    }
}

/// Kdy po spuštění záznamu zamknout expozici a bílou. Telefon se často zvedá ze země až se zmáčknutým záznamem
/// a zamklo by se podle tmavé dlažby.
struct SettleWatch {
    /// Déle se nečeká, jas by se měnil uprostřed záběru.
    static let longest = 4.0
    private var calm: Double?

    /// `time` běží od začátku záznamu. Vrací true, když je čas zamknout.
    mutating func ready(time: Double, flat: Bool, adjusting: Bool, off: Double, moving: Bool) -> Bool {
        if time >= Self.longest { return true }
        guard !flat, !adjusting, !moving, abs(off) < 0.25 else {
            calm = nil
            return false
        }
        let since = calm ?? time
        calm = since
        return time - since >= 0.3 || time < 0.05 // ustálený obraz se zamkne hned při spuštění
    }
}

/// Přepíše otočení obrazu v hotovém souboru, aniž by se sáhlo na obraz.
enum MovieTurn {
    /// Matice pro otočení o `turns` čtvrtin, čísla ve formátu 16.16 a 2.30 jako v hlavičce stopy.
    static func matrix(turns: Int, width: Int, height: Int) -> [Int32] {
        let one: Int32 = 1 << 16, w = Int32(width) << 16, h = Int32(height) << 16
        switch ((turns % 4) + 4) % 4 {
        case 1: return [0, one, 0, -one, 0, 0, h, 0, 1 << 30]
        case 2: return [-one, 0, 0, 0, -one, 0, w, h, 1 << 30]
        case 3: return [0, -one, 0, one, 0, 0, 0, w, 1 << 30]
        default: return [one, 0, 0, 0, one, 0, 0, 0, 1 << 30]
        }
    }

    /// Kde v souboru leží matice obrazové stopy. `read` vrátí daný počet bajtů od daného místa.
    static func matrixOffset(size: UInt64, read: (UInt64, Int) -> [UInt8]?) -> UInt64? {
        func number(_ b: ArraySlice<UInt8>) -> UInt64 { b.reduce(0) { $0 << 8 | UInt64($1) } }
        func boxes(from start: UInt64, to end: UInt64) -> [(name: String, body: UInt64, end: UInt64)] {
            var list: [(name: String, body: UInt64, end: UInt64)] = []
            var at = start
            while at + 8 <= end, list.count < 10_000, let head = read(at, 8), head.count == 8 {
                var length = number(head[0..<4]), header: UInt64 = 8
                if length == 1 {
                    guard let more = read(at + 8, 8), more.count == 8 else { break }
                    length = number(more[0..<8])
                    header = 16
                } else if length == 0 {
                    length = end - at
                }
                guard length >= header, length <= end - at else { break }
                list.append((String(decoding: head[4..<8], as: UTF8.self), at + header, at + length))
                at += length
            }
            return list
        }
        guard let movie = boxes(from: 0, to: size).last(where: { $0.name == "moov" }) else { return nil }
        for track in boxes(from: movie.body, to: movie.end) where track.name == "trak" {
            let parts = boxes(from: track.body, to: track.end)
            guard let media = parts.first(where: { $0.name == "mdia" }), let head = parts.first(where: { $0.name == "tkhd" }),
                  let handler = boxes(from: media.body, to: media.end).first(where: { $0.name == "hdlr" }),
                  let kind = read(handler.body + 8, 4), kind == Array("vide".utf8), let version = read(head.body, 1)?.first else { continue }
            let place = head.body + (version == 1 ? 52 : 40)
            return place + 36 <= head.end ? place : nil
        }
        return nil
    }

    /// Vrátí false, když soubor nemá čekanou stavbu. Pak zůstane beze změny.
    static func set(_ url: URL, turns: Int, width: Int, height: Int) -> Bool {
        guard let file = try? FileHandle(forUpdating: url) else { return false }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd(),
              let place = matrixOffset(size: size, read: { at, count in
                  guard (try? file.seek(toOffset: at)) != nil, let data = try? file.read(upToCount: count) else { return nil }
                  return [UInt8](data)
              }) else { return false }
        var bytes = Data()
        for value in matrix(turns: turns, width: width, height: height) {
            withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) }
        }
        do {
            try file.seek(toOffset: place)
            try file.write(contentsOf: bytes)
            return true
        } catch {
            return false
        }
    }
}
