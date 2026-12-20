import AVFoundation

/// Záchrana klipu, u kterého se záznam nestihl řádně ukončit: pád aplikace, vybitá baterie.
/// Zapisovač ukládá soubor po kouskách, takže chybí nanejvýš poslední okamžik.
enum ClipRescue {
    private static let key = "unfinishedClip"

    /// Poznamená, že se do souboru právě nahrává. Když aplikace skončí dřív než `close`, poznámka zůstane.
    static func open(_ url: URL) { UserDefaults.standard.set(url.lastPathComponent, forKey: key) }

    static func close(_ url: URL) {
        if UserDefaults.standard.string(forKey: key) == url.lastPathComponent {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// Klip, který po minulém spuštění zůstal nedokončený.
    static func unfinished(in folder: URL) -> URL? {
        guard let name = UserDefaults.standard.string(forKey: key) else { return nil }
        let url = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        UserDefaults.standard.removeObject(forKey: key)
        return nil
    }

    /// Vrátí délku zachráněného klipu, nil = v souboru ještě nic čitelného není.
    static func rescue(_ url: URL) async -> Double? {
        guard let length = await duration(url) else { return nil }
        await finalize(url, length: length)
        return length
    }

    private static func duration(_ url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let range = try? await track.load(.timeRange), range.duration.seconds > 0 else { return nil }
        return range.duration.seconds
    }

    /// Složí kousky do běžného souboru, kterému rozumí i střihové programy. Obraz ani zvuk se nepřepočítávají.
    /// Když to nejde, třeba kvůli místu, zůstane původní soubor, ten jde přehrát taky.
    private static func finalize(_ url: URL, length: Double) async {
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("zachrana-" + url.lastPathComponent)
        try? FileManager.default.removeItem(at: copy)
        session.outputURL = copy
        session.outputFileType = .mov
        if let items = try? await asset.load(.metadata) { session.metadata = items }
        await session.export()
        // Originál se nahradí, jen když je v kopii opravdu všechno.
        if session.status == .completed, let copied = await duration(copy), copied > length - 0.1 {
            _ = try? FileManager.default.replaceItemAt(url, withItemAt: copy)
        }
        try? FileManager.default.removeItem(at: copy)
    }
}
