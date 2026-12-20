import AVFoundation
import simd

/// Čte {DNG} metadata, která iOS přikládá ke každému RAW snímku.
enum RawMetadata {
    static func dngDictionary(_ metadata: [String: Any]) -> [String: Any] {
        metadata["{DNG}"] as? [String: Any] ?? [:]
    }

    static func parse(_ metadata: [String: Any]) -> RawColorInfo {
        let dng = dngDictionary(metadata)
        var info = RawColorInfo()

        let black = numbers(dng["BlackLevel"])
        if black.count >= 4 {
            info.blackLevel = Array(black.prefix(4))
        } else if let one = black.first {
            info.blackLevel = [one, one, one, one]
        } else {
            info.missing.append("BlackLevel")
        }

        if let white = numbers(dng["WhiteLevel"]).first, white > info.blackLevel[0] {
            info.whiteLevel = white
        } else {
            info.missing.append("WhiteLevel")
        }

        let neutral = numbers(dng["AsShotNeutral"])
        if neutral.count >= 3, neutral.prefix(3).allSatisfy({ $0 > 0.01 }) {
            // Zelená = 1, takže zelený kanál přepálí přesně na hodnotě 1.
            info.neutral = SIMD3(neutral[0], neutral[1], neutral[2]) / neutral[1]
        } else {
            info.missing.append("AsShotNeutral")
        }

        info.colorMatrix1 = matrix(dng["ColorMatrix1"])
        info.colorMatrix2 = matrix(dng["ColorMatrix2"])
        if info.colorMatrix1 == nil && info.colorMatrix2 == nil { info.missing.append("ColorMatrix") }
        if let t = temperature(dng["CalibrationIlluminant1"]) { info.temperature1 = t }
        if let t = temperature(dng["CalibrationIlluminant2"]) { info.temperature2 = t }

        if let exposure = numbers(dng["BaselineExposure"]).first {
            info.baselineExposure = exposure
        } else {
            info.missing.append("BaselineExposure")
        }
        return info
    }

    private static func numbers(_ value: Any?) -> [Double] {
        switch value {
        case let n as NSNumber: return [n.doubleValue]
        case let a as [Any]: return a.flatMap { numbers($0) }
        case let s as String: return s.split(whereSeparator: { " ,".contains($0) }).compactMap { Double($0) }
        default: return []
        }
    }

    private static func matrix(_ value: Any?) -> simd_double3x3? {
        let n = numbers(value)
        guard n.count >= 9 else { return nil }
        let m = simd_double3x3(rows: [
            SIMD3(n[0], n[1], n[2]), SIMD3(n[3], n[4], n[5]), SIMD3(n[6], n[7], n[8]),
        ])
        return abs(m.determinant) > 1e-6 ? m : nil
    }

    /// Kódy světel podle EXIF/DNG.
    private static func temperature(_ value: Any?) -> Double? {
        switch numbers(value).first.map({ Int($0) }) {
        case 17: return 2856
        case 18: return 4874
        case 19: return 6774
        case 20: return 5503
        case 21: return 6504
        case 22: return 7504
        case 23: return 5003
        case 24: return 3200
        default: return nil
        }
    }
}
