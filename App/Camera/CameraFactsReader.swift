import Foundation

/// Údaje o kameře z nastavení a z metadat RAW snímků.
extension CameraFacts {
    /// Co platí pro celý klip. Bere se z prvního snímku.
    static func start(_ s: CameraSettings, lens: String?, width: Int, height: Int,
                      metadata: [String: Any]) -> CameraFacts {
        var facts = CameraFacts()
        let tiff = metadata["{TIFF}"] as? [String: Any], exif = metadata["{Exif}"] as? [String: Any]
        facts.maker = tiff?["Make"] as? String
        facts.camera = tiff?["Model"] as? String
        facts.lens = lens
        facts.lensModel = exif?["LensModel"] as? String
        facts.focal35 = (exif?["FocalLenIn35mmFilm"] as? NSNumber)?.intValue
        facts.fps = s.rate.rawValue
        facts.width = width
        facts.height = height
        facts.codec = s.codec == .hevc ? "\(s.codec.rawValue), \(s.megabits) Mb/s" : s.codec.rawValue
        facts.profile = s.profile.rawValue
        facts.film = s.recordedFilm == .off ? nil : s.recordedFilm.rawValue
        facts.date = Date()
        return facts
    }

    /// Hodnoty, které se za záznamu můžou měnit, třeba ISO v automatice. Volá se jen občas, stačí to na rozsah.
    mutating func watch(_ metadata: [String: Any], info: RawColorInfo, white: WhiteBalance) {
        let exif = metadata["{Exif}"] as? [String: Any]
        if let iso = (exif?["ISOSpeedRatings"] as? [NSNumber])?.first?.doubleValue { add(iso: iso) }
        if let seconds = (exif?["ExposureTime"] as? NSNumber)?.doubleValue { add(shutter: seconds) }
        if case .manual(let kelvin, let shade) = white {
            add(kelvin: kelvin)
            tint = shade
        } else if let solved = ColorScience.solveWhite(info) {
            // Bílá z automatiky je teplota světla, jak ji kamera odhadla. Odstín z ní neznáme.
            add(kelvin: ColorScience.temperature(of: solved.xy))
        }
    }
}
