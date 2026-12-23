import SwiftUI

/// Začátek a konec klipu pro export. Původní soubor se nestříhá.
struct TrimPanel: View {
    @Binding var start: Double?
    @Binding var end: Double?
    let position: Double
    let duration: Double
    let seek: (Double) -> Void

    private func clock(_ seconds: Double) -> String {
        String(format: "%d:%04.1f", Int(max(seconds, 0)) / 60, max(seconds, 0).truncatingRemainder(dividingBy: 60))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                button("Začátek tady", "arrow.right.to.line") {
                    start = position < 0.05 ? nil : position
                    if let end, end <= position + 0.1 { self.end = nil }
                }
                button("Konec tady", "arrow.left.to.line") {
                    end = position > duration - 0.05 ? nil : position
                    if let start, start >= position - 0.1 { self.start = nil }
                }
                if start != nil || end != nil {
                    button("Celý klip", "arrow.counterclockwise") {
                        start = nil
                        end = nil
                    }
                }
            }
            GeometryReader { geo in
                let from = geo.size.width * share(start ?? 0), to = geo.size.width * share(end ?? duration)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(white: 0.25))
                    Capsule().fill(Color.accent).frame(width: max(to - from, 3)).offset(x: from)
                    Rectangle().fill(.white).frame(width: 2).offset(x: geo.size.width * share(position))
                }
            }
            .frame(height: 8)
            HStack {
                Button(clock(start ?? 0)) { seek(start ?? 0) }
                Spacer()
                Text("Vybráno \(clock((end ?? duration) - (start ?? 0)))")
                Spacer()
                Button(clock(end ?? duration)) { seek(end ?? duration) }
            }
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            Text("Export vezme jen vybranou část. Klip v aplikaci zůstane celý.")
                .font(.system(size: 12)).foregroundStyle(Color(white: 0.7))
        }
    }

    private func share(_ time: Double) -> CGFloat { CGFloat(min(max(time / max(duration, 0.01), 0), 1)) }

    private func button(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12).frame(minHeight: 36)
                .background(Color.tile, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
