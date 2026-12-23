import AVFoundation
import CoreVideo
import Foundation

/// Co se má s klipem udělat, než se obarví.
struct LensRecipe: Equatable {
    var settings = LensSettings.off
    var texture = LensTexture()
    /// Ohnisko přepočtené na kinofilm, jak ho zapsala kamera.
    var equivalent = 24.0
    /// Skutečný čas závěrky při natáčení ve vteřinách, 0 = neznámý, bere se jako velmi krátký.
    var exposure = 0.0

    /// Klip natočený načisto potřebuje dodat zrno, i když je objektiv vypnutý.
    var isNeeded: Bool { settings.isNeeded || (texture.film != .off && (!texture.baked || settings.weave)) }

    init() {}

    init(_ note: ClipNote) {
        settings = note.lens ?? .off
        if let film = note.film.flatMap({ FilmTexture(rawValue: $0) }) {
            texture = LensTexture(film: film, baked: false)
        } else {
            texture = LensTexture(film: note.camera?.film.flatMap { FilmTexture(rawValue: $0) } ?? .off, baked: true)
        }
        if let focal = note.camera?.focal35, focal >= 10, focal <= 400 { equivalent = Double(focal) }
        if let shutter = note.camera?.shutter { exposure = (shutter.low + shutter.high) / 2 }
    }
}

/// Počítá objektiv mimo hlavní vlákno pro přehrávač a náhledy.
final class LensStage: @unchecked Sendable {
    private let queue = DispatchQueue(label: "objektiv", qos: .userInitiated, autoreleaseFrequency: .workItem)
    // Jen fronta `queue`
    private let shelf = LensNetShelf()
    private var fast: LensRenderer?
    private var full: LensRenderer?

    /// `long` je delší strana výsledku, nil = velikost klipu. `fresh` = na předchozí snímek se nenavazuje.
    func run(_ image: CVPixelBuffer, clip: ClipSource, time: Double, recipe: LensRecipe, quality: LensRenderer.Quality,
             long: Int?, fresh: Bool, done: @escaping @MainActor (Result<(CVPixelBuffer, LensReadout), Error>) -> Void) {
        queue.async {
            let result = Result { () -> (CVPixelBuffer, LensReadout) in
                let renderer: LensRenderer
                if quality == .fast {
                    if self.fast == nil { self.fast = try LensRenderer(shelf: self.shelf) }
                    self.full = nil // velké obrázky mají stovky MB, při přehrávání nejsou potřeba
                    renderer = self.fast!
                } else {
                    if self.full == nil { self.full = try LensRenderer(shelf: self.shelf) }
                    renderer = self.full!
                }
                if fresh { renderer.reset() }
                let size = LensRenderer.size(clip, long: long)
                let output = try LensRenderer.buffer(size.width, size.height, is420: clip.is420)
                // Stojící snímek nemá na co navázat, pohyb se pozná podle vedlejšího snímku v souboru.
                let next = fresh && quality == .full && recipe.settings.shutter > 0 ? Self.neighbor(clip, of: time) : nil
                try renderer.render(image, clip: clip, recipe: recipe, time: time, quality: quality, next: next, into: output)
                return (output, renderer.readout)
            }
            Task { @MainActor in done(result) }
        }
    }

    /// Snímek hned za daným časem, u posledního snímku ten před ním.
    private static func neighbor(_ clip: ClipSource, of time: Double) -> LensNeighbor? {
        let asset = AVURLAsset(url: clip.url)
        // Fronta `queue` stejně čeká na výsledek a soubor je místní.
        guard clip.fps > 0, let track = asset.tracks(withMediaType: .video).first else { return nil }
        func read(from start: Double, to end: Double) -> LensNeighbor? {
            guard end > max(start, 0), let reader = try? AVAssetReader(asset: asset),
                  let output = try? ClipSource.readerOutput(track, settings: clip.pixelSettings), reader.canAdd(output) else { return nil }
            reader.add(output)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: max(start, 0), preferredTimescale: 60000),
                                           end: CMTime(seconds: end, preferredTimescale: 60000))
            guard reader.startReading() else { return nil }
            defer { reader.cancelReading() }
            while let sample = output.copyNextSampleBuffer() {
                let at = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if let image = CMSampleBufferGetImageBuffer(sample), abs(at - time) > 0.4 / clip.fps {
                    return LensNeighbor(image: image, time: at)
                }
            }
            return nil
        }
        return read(from: time + 0.5 / clip.fps, to: time + 2.5 / clip.fps) ?? read(from: time - 1.6 / clip.fps, to: time - 0.4 / clip.fps)
    }
}
