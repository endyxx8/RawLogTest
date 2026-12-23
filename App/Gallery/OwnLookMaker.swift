import CoreGraphics
import ImageIO
import PhotosUI
import SwiftUI

/// Vyrobí vzhled podle obrázků z Fotek, třeba podle snímků z filmu.
struct OwnLookMaker: View {
    let made: (FilmLook) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picked: [PhotosPickerItem] = []
    @State private var pictures: [LookMaker.Picture] = []
    @State private var small: [CGImage] = []
    @State private var name = ""
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PhotosPicker(selection: $picked, maxSelectionCount: 40, matching: .images) {
                        Label(pictures.isEmpty ? "Vybrat obrázky" : "Změnit výběr (\(pictures.count))", systemImage: "photo.on.rectangle")
                    }
                    if !small.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(Array(small.enumerated()), id: \.offset) { _, image in
                                    Image(decorative: image, scale: 1).resizable().scaledToFit().frame(height: 54)
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                }
                            }
                        }
                    }
                    if working { ProgressView("Měří se barvy") }
                } footer: {
                    Text("Nejlíp funguje 10 až 20 různých snímků ze stejného filmu. Z jednoho obrázku nejde poznat, co je barva filmu a co barva scény, takže vyjde jen přibližně.")
                }
                Section("Název") { TextField("Můj vzhled", text: $name) }
            }
            .navigationTitle("Vzhled z obrázků")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Zrušit") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Vyrobit") { make() }.disabled(pictures.isEmpty || working)
                }
            }
        }
        .task(id: picked) { await load() }
    }

    private func load() async {
        guard !picked.isEmpty else { return }
        working = true
        defer { working = false }
        var found: [LookMaker.Picture] = [], shown: [CGImage] = []
        for item in picked {
            if Task.isCancelled { return }
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let result = await Task.detached(priority: .userInitiated) { Self.measure(data) }.value
            if let result {
                found.append(result.points)
                shown.append(result.image)
            }
        }
        pictures = found
        small = shown
    }

    private func make() {
        working = true
        let from = pictures, title = OwnLooks.freeName(name)
        Task {
            let look = await Task.detached(priority: .userInitiated) { LookMaker.make(from, name: title) }.value
            OwnLooks.add(look)
            working = false
            made(look)
            dismiss()
        }
    }

    /// Zmenší obrázek na pár tisíc bodů a převede je do Lab. Černé pruhy nad a pod filmem vynechá.
    private nonisolated static func measure(_ data: Data) -> (points: LookMaker.Picture, image: CGImage)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 120,
                kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { memory -> Bool in
            guard let context = CGContext(data: memory.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var points = LookMaker.Picture()
        points.reserveCapacity(w * h)
        for y in 0..<h {
            let row = y * w * 4
            if (0..<w).allSatisfy({ max(bytes[row + $0 * 4], bytes[row + $0 * 4 + 1], bytes[row + $0 * 4 + 2]) < 10 }) { continue }
            for x in 0..<w {
                let i = row + x * 4
                points.append(LookMaker.lab(SIMD3(Double(bytes[i]), Double(bytes[i + 1]), Double(bytes[i + 2])) / 255))
            }
        }
        return points.count > 200 ? (points, image) : nil
    }
}
