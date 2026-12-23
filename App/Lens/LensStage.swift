import CoreVideo
import Foundation

/// Co se má s klipem udělat, než se obarví.
struct LensRecipe: Equatable {
    var settings = LensSettings.off
    var texture = LensTexture()
    /// Ohnisko přepočtené na kinofilm, jak ho zapsala kamera.
    var equivalent = 24.0

    /// Klip natočený načisto potřebuje dodat zrno, i když je objektiv vypnutý.
    var isNeeded: Bool { settings.isOn || (!texture.baked && texture.film != .off) }

    init() {}

    init(_ note: ClipNote) {
        settings = note.lens ?? .off
        if let film = note.film.flatMap({ FilmTexture(rawValue: $0) }) {
            texture = LensTexture(film: film, baked: false)
        } else {
            texture = LensTexture(film: note.camera?.film.flatMap { FilmTexture(rawValue: $0) } ?? .off, baked: true)
        }
        if let focal = note.camera?.focal35, focal >= 10, focal <= 400 { equivalent = Double(focal) }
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
                try renderer.render(image, clip: clip, settings: recipe.settings, equivalent: recipe.equivalent,
                                    texture: recipe.texture, time: time, quality: quality, into: output)
                return (output, renderer.readout)
            }
            Task { @MainActor in done(result) }
        }
    }
}
