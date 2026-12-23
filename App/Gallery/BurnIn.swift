import CoreGraphics
import Metal
import UIKit

/// Co se vypálí do obrazu denních prací: název klipu, časový kód a klapka.
struct BurnIn: Equatable {
    var title: String
    var slate: String?
    /// Číslo prvního snímku klipu a počet snímků za vteřinu.
    var start = 0
    var base = 24

    init(name: String, note: ClipNote, fps: Double) {
        title = (name as NSString).deletingPathExtension
        slate = note.slateText
        base = max(Int(fps.rounded()), 1)
        start = note.camera?.timecode.flatMap { TimecodeMath.frame(text: $0, base: base) } ?? 0
    }

    func timecode(at seconds: Double) -> String {
        TimecodeMath.text(frame: start + Int((seconds * Double(base)).rounded()), base: base)
    }
}

/// Kreslí popisek pro export. Text se mění každý snímek, proto je proužek co nejmenší.
final class BurnInMaker {
    private let device: MTLDevice
    private let burn: BurnIn
    private let width: Int
    private let height: Int
    private let top: Int
    private let font: CGFloat
    private let texture: MTLTexture

    init?(_ burn: BurnIn, width: Int, height: Int, device: MTLDevice) {
        self.burn = burn
        self.device = device
        font = max(CGFloat(min(width, height)) * 0.028, 14)
        self.width = width
        self.height = Int(font * 1.9)
        top = height - self.height - Int(font * 0.6)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: self.height, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        self.texture = texture
    }

    func label(at seconds: Double) -> GalleryLabel? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { memory -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: memory.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            let style: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: font, weight: .semibold), .foregroundColor: UIColor.white]
            func write(_ text: String, right: Bool) {
                let words = NSAttributedString(string: text, attributes: style), size = words.size()
                let x = right ? CGFloat(width) - size.width - font * 1.4 : font * 1.4
                let y = (CGFloat(height) - size.height) / 2
                UIColor.black.withAlphaComponent(0.55).setFill()
                UIBezierPath(roundedRect: CGRect(x: x - font * 0.5, y: y - font * 0.15, width: size.width + font, height: size.height + font * 0.3),
                             cornerRadius: font * 0.3).fill()
                words.draw(at: CGPoint(x: x, y: y))
            }
            write([burn.slate, burn.title].compactMap { $0 }.joined(separator: "  ·  "), right: false)
            write(burn.timecode(at: seconds), right: true)
            return true
        }
        guard drawn else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: width * 4)
        return GalleryLabel(texture: texture, x: 0, y: top)
    }
}
