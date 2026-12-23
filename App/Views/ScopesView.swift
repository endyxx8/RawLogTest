import SwiftUI

/// Graf v rohu obrazu. Klepnutím se přepne na další.
struct ScopeView: View {
    let kind: ScopeKind
    let histogram: [UInt32]
    /// Kde v logu leží přepal senzoru.
    let clipCode: Double
    @ObservedObject var scopes: ScopeMaker
    let next: () -> Void

    var body: some View {
        content
            .contentShape(Rectangle())
            .onTapGesture { next() }
            .onAppear { scopes.appeared() }
            .onDisappear { scopes.disappeared() }
            .accessibilityElement()
            .accessibilityLabel(kind.rawValue)
            .accessibilityHint("Přepne na další graf")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { next() }
    }

    @ViewBuilder private var content: some View {
        switch kind {
        case .histogram:
            HistogramView(bins: histogram, clipCode: clipCode).frame(width: 112, height: 52)
        case .waveform, .parade:
            TraceView(image: image, parade: kind == .parade, clipCode: clipCode).frame(width: 196, height: 92)
        case .vectorscope:
            VectorscopeView(image: image).frame(width: 116, height: 116)
        }
    }

    /// Po přepnutí nesmí zůstat obrázek předchozího grafu.
    private var image: CGImage? {
        guard let picture = scopes.picture, picture.kind == kind else { return nil }
        return picture.image
    }
}

/// Waveform nebo RGB parade. Dole je nula, nahoře plný rozsah logu.
private struct TraceView: View {
    let image: CGImage?
    let parade: Bool
    let clipCode: Double

    var body: some View {
        Canvas { context, size in
            let margin: CGFloat = 30 // vlevo jsou popisky
            let plot = CGRect(x: margin, y: 0, width: size.width - margin, height: size.height)
            if let image {
                context.draw(Image(decorative: image, scale: 1), in: plot)
            }
            func line(_ name: String, _ code: Double, _ color: Color) {
                let y = plot.height * CGFloat(1 - min(max(code, 0), 1))
                var path = Path()
                path.move(to: CGPoint(x: plot.minX, y: y))
                path.addLine(to: CGPoint(x: plot.maxX, y: y))
                context.stroke(path, with: .color(color.opacity(0.8)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 2]))
                let text = Text(name).font(.system(size: 8, weight: .semibold)).foregroundColor(color)
                context.draw(text, at: CGPoint(x: plot.minX - 3, y: min(max(y, 5), plot.height - 5)), anchor: .trailing)
            }
            line("Přepal", clipCode, .red)
            line("Šedá", ScopeMath.grey, .white)
            line("Černá", ScopeMath.black, Color(white: 0.6))
            if parade {
                var path = Path()
                for i in 1..<3 {
                    let x = plot.minX + plot.width * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }
                context.stroke(path, with: .color(.white.opacity(0.25)), lineWidth: 0.5)
            }
        }
        .padding(4)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Barvy podle odstínu (směr) a sytosti (vzdálenost od středu).
private struct VectorscopeView: View {
    let image: CGImage?

    var body: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) / 2
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            func place(_ p: SIMD2<Double>) -> CGPoint {
                CGPoint(x: center.x + radius * CGFloat(p.x), y: center.y - radius * CGFloat(p.y))
            }

            var lines = Path(ellipseIn: circle.insetBy(dx: 0.5, dy: 0.5))
            lines.move(to: place(SIMD2<Double>(-1, 0)))
            lines.addLine(to: place(SIMD2<Double>(1, 0)))
            lines.move(to: place(SIMD2<Double>(0, -1)))
            lines.addLine(to: place(SIMD2<Double>(0, 1)))
            context.stroke(lines, with: .color(.white.opacity(0.25)), lineWidth: 0.5)

            if let image {
                context.draw(Image(decorative: image, scale: 1), in: circle)
            }

            // Pleť leží podél téhle čáry, liší se jen vzdáleností od středu.
            let angle = ScopeMath.skinAngle * Double.pi / 180
            let end = SIMD2<Double>(cos(angle), sin(angle))
            var skin = Path()
            skin.move(to: center)
            skin.addLine(to: place(end))
            context.stroke(skin, with: .color(Color.accent.opacity(0.9)), lineWidth: 0.75)
            let name = Text("Pleť").font(.system(size: 8, weight: .semibold)).foregroundColor(Color.accent)
            context.draw(name, at: CGPoint(x: 0, y: 0), anchor: .topLeading)

            for rgb in ScopeMath.targets {
                let at = place(ScopeMath.chroma(rgb * 0.75))
                let box = CGRect(x: at.x - 3, y: at.y - 3, width: 6, height: 6)
                let color = Color(red: max(rgb.x, 0.35), green: max(rgb.y, 0.35), blue: max(rgb.z, 0.35))
                context.stroke(Path(box), with: .color(color), lineWidth: 1)
            }
        }
        .padding(4)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: Šedá karta

/// Ukazuje, kterou část obrazu měří šedá karta. Měří se střed celého snímače, ne výřezu.
struct GreyCardFrame: View {
    let raw: (width: Int, height: Int)
    /// Rozměr obrazu naležato a kolik bodů snímače má jeden jeho pixel.
    let shown: (width: Int, height: Int)
    let scale: Int
    /// Šířka obrazu na displeji.
    let width: Double
    let upright: Bool
    /// Nasazený anamorfot roztahuje náhled podél šířky senzoru, rámeček se roztáhne s ním.
    var squeeze: Double = 1

    var body: some View {
        let across = width / Double((upright ? shown.height : shown.width) * scale)
        let pointLong = upright ? across * squeeze : across
        let pointShort = upright ? across : across / squeeze
        let long = Double(raw.width) * GreyCard.area * pointLong
        let short = Double(raw.height) * GreyCard.area * pointShort
        RoundedRectangle(cornerRadius: 3)
            .stroke(Color.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            .frame(width: upright ? short : long, height: upright ? long : short)
    }
}

struct GreyCardButton: View {
    let busy: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Label(busy ? "Měřím…" : "Šedá karta", systemImage: "viewfinder")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(enabled ? 1 : 0.4))
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(Color.tile, in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}
