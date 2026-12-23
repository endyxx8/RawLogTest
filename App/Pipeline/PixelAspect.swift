import AVFoundation

/// Značka poměru pixelu (atom pasp) pro klipy z nasazeného anamorfotu. Pixely se nemění,
/// střižna podle značky obraz sama narovná.
enum PixelAspectTag {
    /// Nastavení zapisovače se značkou. Apple ji vede mezi hlavními klíči, starší popis uvnitř
    /// vlastností komprese, proto obě místa. Která projde, rozhodne `canApply`.
    static func settings(_ base: [String: Any], _ aspect: (horizontal: Int, vertical: Int)) -> [[String: Any]] {
        let value: [String: Any] = [
            AVVideoPixelAspectRatioHorizontalSpacingKey: aspect.horizontal,
            AVVideoPixelAspectRatioVerticalSpacingKey: aspect.vertical,
        ]
        var top = base
        top[AVVideoPixelAspectRatioKey] = value
        var inner = base
        var compression = base[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
        compression[AVVideoPixelAspectRatioKey] = value
        inner[AVVideoCompressionPropertiesKey] = compression
        return [top, inner]
    }

    static func attach(_ aspect: (horizontal: Int, vertical: Int), to buffer: CVPixelBuffer) {
        let value: [String: Any] = [
            kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String: aspect.horizontal,
            kCVImageBufferPixelAspectRatioVerticalSpacingKey as String: aspect.vertical,
        ]
        CVBufferSetAttachment(buffer, kCVImageBufferPixelAspectRatioKey, value as CFDictionary, .shouldPropagate)
    }

    /// Z rozšíření popisu formátu, třeba "2:1". Nil = značka chybí.
    static func read(_ extensions: [String: Any]) -> String? {
        guard let value = extensions[kCMFormatDescriptionExtension_PixelAspectRatio as String] as? [String: Any],
              let h = (value[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String] as? NSNumber)?.intValue,
              let v = (value[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String] as? NSNumber)?.intValue
        else { return nil }
        return "\(h):\(v)"
    }
}
