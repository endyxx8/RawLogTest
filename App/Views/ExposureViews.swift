import SwiftUI

/// Malá legenda k zapnutému false color.
struct ExposureLegend: View {
    let zones: Bool

    private var rows: [(color: SIMD3<Double>, text: String)] {
        if zones {
            let steps = (ExposureZones.lowest...ExposureZones.highest).reversed().map { zone in
                (color: ExposureZones.color(zone), text: zone == 0 ? "0 šedá" : zone > 0 ? "+\(zone)" : "−\(-zone)")
            }
            return [(color: ExposureZones.clipped, text: "přepal")] + steps
        }
        // Barvy jako ve funkci falseColor v Shaders.metal.
        return [
            (SIMD3(1.00, 0.10, 0.10), "přepal"), (SIMD3(1.00, 0.55, 0.10), "do ½ EV"),
            (SIMD3(0.95, 0.60, 0.65), "pleť"), (SIMD3(0.20, 0.75, 0.30), "šedá 18 %"),
            (SIMD3(0.10, 0.25, 0.80), "−4 EV"), (SIMD3(0.35, 0.10, 0.55), "−6 EV"),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color(red: row.color.x, green: row.color.y, blue: row.color.z))
                        .frame(width: 10, height: 8)
                    Text(row.text).font(.system(size: 9, weight: .medium).monospacedDigit()).foregroundStyle(.white)
                }
            }
        }
        .padding(5)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(zones ? "Legenda EV zón" : "Legenda false color")
    }
}

/// Podržení prstu na obraze ukáže, o kolik EV je místo od střední šedé a od přepalu.
/// Klepnutí na ostření zůstává, jak bylo.
struct SpotMeterGesture: ViewModifier {
    @ObservedObject var spot: SpotMeter
    let enabled: Bool
    let width: Double
    let height: Double
    let quarterTurns: Int
    let loupe: Bool

    @State private var finger: CGPoint?
    @State private var start: CGPoint?
    @State private var active = false
    @State private var touch = 0

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in changed(value.location, from: value.startLocation) }
                    .onEnded { _ in ended() },
                including: enabled ? .all : .subviews)
            .overlay { marker }
    }

    @ViewBuilder private var marker: some View {
        if active, let finger {
            // Údaj nad prstem, u okraje se posune dovnitř, ať není useknutý.
            let x: Double = min(max(Double(finger.x), 90), max(width - 90, 90))
            let y: Double = Double(finger.y) > 60 ? Double(finger.y) - 38 : Double(finger.y) + 38
            ZStack {
                Circle().stroke(Color.accent, lineWidth: 1.5).frame(width: 28, height: 28).position(finger)
                if let reading = spot.reading {
                    Badge(reading.text, color: reading.toClip > 0.05 ? .white : .red)
                        .fixedSize()
                        .position(x: x, y: y)
                }
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(spot.reading.map { "Bodové měření, " + $0.text } ?? "Bodové měření")
        }
    }

    private func changed(_ location: CGPoint, from origin: CGPoint) {
        finger = location
        if start == nil || start != origin {
            // Nový dotek. Měřit se začne, až prst chvíli vydrží na místě.
            start = origin
            touch += 1
            let id = touch
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard touch == id, let start, let finger, !active, distance(start, finger) < 12 else { return }
                active = true
                spot.holding = true
                spot.point = sensorPoint(finger)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        } else if active {
            spot.point = sensorPoint(location)
        }
    }

    private func ended() {
        start = nil
        guard active else { return }
        touch += 1
        let id = touch
        // Údaj chvíli zůstane, ať jde po zvednutí prstu dočíst.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if touch == id { spot.holding = false } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard touch == id else { return }
            active = false
            spot.point = nil
        }
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = Double(a.x - b.x), dy = Double(a.y - b.y)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Stejný převod jako v shaderu náhledu: lupa, pak otočení na senzor.
    private func sensorPoint(_ p: CGPoint) -> CGPoint {
        let zoom = loupe ? 3.0 : 1.0
        let u = (Double(p.x) / max(width, 1) - 0.5) / zoom + 0.5
        let v = (Double(p.y) / max(height, 1) - 0.5) / zoom + 0.5
        switch quarterTurns {
        case 1: return CGPoint(x: v, y: 1 - u)
        case 2: return CGPoint(x: 1 - u, y: 1 - v)
        case 3: return CGPoint(x: 1 - v, y: u)
        default: return CGPoint(x: u, y: v)
        }
    }
}
