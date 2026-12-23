import Foundation

/// Jeden řádek záznamu pohybu.
struct MotionSample: Equatable {
    /// Sekundy od začátku prvního snímku klipu. Vzorky před ním mají záporný čas.
    var time: Double
    /// Otáčení kolem os telefonu v rad/s, osy a znaménka jako v CoreMotion (pravotočivě).
    var rotation: SIMD3<Double>
    /// Zrychlení v g. Na rozdíl od CoreMotion míří v klidu nahoru, tak to chce Gyroflow.
    var acceleration: SIMD3<Double>
}

/// Co se o klipu napíše do hlavičky .gcsv.
struct GyroHeader {
    /// Model telefonu, třeba iPhone16,1.
    var id: String
    var app: String
    var videoFile: String
    /// Objektiv, třeba 1x 24mm. Gyroflow ho ukáže u klipu.
    var lens: String
    var start: Date
    /// Doba vyčtení celého snímku v ms. iOS ji neprozradí, proto zatím chybí.
    var readoutMilliseconds: Double?
}

/// Soubor pro stabilizaci v Gyroflow podle docs.gyroflow.xyz/app/technical-details/gcsv-format.
/// Bez CoreMotion, aby šel vyzkoušet při sestavení.
enum GyroLog {
    static let fileExtension = "gcsv"
    /// O kolik dřív a déle než obraz se pohyb zapisuje. Gyroflow si s tím poradí a synchronizace má rezervu.
    static let before = 0.3
    static let after = 0.3

    // Celá čísla místo desetinných: soubor je asi třikrát menší.
    static let timeScale = 0.000_001
    static let gyroScale = 0.000_01
    static let accelScale = 0.000_1

    /// Osy v pořadí, které Gyroflow čte: nahoru, doleva, k natáčejícímu. Telefon naležato s tlačítkem
    /// vpravo (tak leží senzor) má v CoreMotion x nahoru, y doleva a z ven z displeje, tedy proti objektivu.
    /// Nezávisí na tom, jak se telefon drží: osy patří senzoru a klip na výšku je jen otočený.
    static let orientation = "XYZ"

    static func file(for clip: URL) -> URL {
        clip.deletingPathExtension().appendingPathExtension(fileExtension)
    }

    /// Gyroflow čte hlavičku jen z prvních 500 bajtů a jako text UTF-8. Proto jen krátké ASCII bez čárek.
    static func header(_ h: GyroHeader) -> String {
        var lines = ["GYROFLOW IMU LOG", "version,1.3", "id,\(plain(h.id))", "orientation,\(orientation)",
                     "vendor,RawLog", "fwversion,\(plain(h.app))", "videofilename,\(plain(h.videoFile))",
                     "lens_info,\(plain(h.lens))", "timestamp,\(Int(h.start.timeIntervalSince1970))"]
        if let readout = h.readoutMilliseconds, readout > 0 {
            lines.append(String(format: "frame_readout_time,%.3f", readout))
            lines.append("frame_readout_direction,0")
        }
        lines += ["tscale,\(number(timeScale))", "gscale,\(number(gyroScale))", "ascale,\(number(accelScale))",
                  "t,gx,gy,gz,ax,ay,az"]
        return lines.joined(separator: "\n") + "\n"
    }

    static func row(_ s: MotionSample) -> String {
        func n(_ v: Double, _ scale: Double) -> Int {
            let x = (v / scale).rounded()
            return x.isFinite ? Int(max(min(x, 1e15), -1e15)) : 0
        }
        let g = s.rotation, a = s.acceleration
        return "\(n(s.time, timeScale)),\(n(g.x, gyroScale)),\(n(g.y, gyroScale)),\(n(g.z, gyroScale)),"
            + "\(n(a.x, accelScale)),\(n(a.y, accelScale)),\(n(a.z, accelScale))\n"
    }

    /// Spojí gyroskop se zrychlením, které chodí zvlášť a v jiných okamžicích. Zrychlení se dopočítá
    /// do času každého vzorku gyroskopu a otočí znaménko: CoreMotion v klidu ukazuje tíhu dolů.
    /// Časy jsou v sekundách hodin telefonu, `start` je začátek prvního snímku ve stejných hodinách.
    static func merge(gyro: [(time: Double, value: SIMD3<Double>)], accel: [(time: Double, value: SIMD3<Double>)],
                      start: Double) -> [MotionSample] {
        var result: [MotionSample] = []
        result.reserveCapacity(gyro.count)
        var j = 0
        for g in gyro {
            var a = SIMD3<Double>()
            if !accel.isEmpty {
                while j + 1 < accel.count && accel[j + 1].time <= g.time { j += 1 }
                let first = accel[j]
                if g.time <= first.time || j + 1 >= accel.count {
                    a = first.value
                } else {
                    let next = accel[j + 1]
                    let span = next.time - first.time
                    let part: Double = span > 0 ? (g.time - first.time) / span : 0
                    a = first.value + (next.value - first.value) * part
                }
            }
            result.append(MotionSample(time: g.time - start, rotation: g.value, acceleration: -a))
        }
        return result
    }

    /// Vzorky, které ke klipu patří: od chvilky před prvním snímkem do chvilky po posledním.
    static func keeps(_ time: Double, start: Double, end: Double?) -> Bool {
        guard time >= start - before else { return false }
        if let end { return time <= end + after }
        return true
    }

    // MARK: Soubory, které patří ke klipu

    /// Soubory se stejným názvem jako klip, které s ním mají jít smazat nebo sdílet. Klip se nikdy
    /// nepřejmenovává, ani při záchraně po pádu, takže název sedí pořád.
    static func companions(of clip: URL) -> [URL] {
        let gyro = file(for: clip)
        return FileManager.default.fileExists(atPath: gyro.path) ? [gyro] : []
    }

    static func removeCompanions(of clip: URL) {
        for url in companions(of: clip) { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Pomůcky

    static func plain(_ text: String) -> String {
        var result = ""
        for c in text {
            if c == "×" {
                result.append("x")
            } else if c.isASCII, let ascii = c.asciiValue, ascii >= 32, ascii < 127, c != ",", c != "\"" {
                result.append(c)
            } else {
                result.append("_")
            }
        }
        return String(result.prefix(60))
    }

    private static func number(_ v: Double) -> String { String(format: "%.6f", v) }
}
